import AppKit
import SwiftUI

/// Now Playing state for whatever app is playing (Spotify, Music, browsers…).
///
/// Since macOS 15.4 MediaRemote only answers Apple-signed processes, so the data comes from a
/// long-running `osascript` (JavaScript for Automation) helper that polls MediaRemote and
/// prints a JSON line whenever something changes. Commands go through one-shot osascript calls.
@Observable @MainActor
final class MediaController {
    private(set) var title = ""
    private(set) var artist = ""
    private(set) var album = ""
    private(set) var appName = ""
    private(set) var bundleID = ""
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var artwork: NSImage?
    private(set) var appIcon: NSImage?
    private(set) var accent: Color = .white
    /// Bumps when playback starts fresh (another app, or after a 10s+ pause), so a live
    /// activity the user hid stays hidden for that listening session only.
    private(set) var playSession = 0
    private var elapsedBase: Double = 0
    private var elapsedStamp = Date()

    @ObservationIgnored private var pausedAt: Date?
    private struct ArtworkTrack: Hashable {
        let title: String
        let artist: String
        let album: String
        let bundle: String
    }

    @ObservationIgnored private var hasPlayerArtwork = false
    @ObservationIgnored private var artworkTrack: ArtworkTrack?
    @ObservationIgnored private var artworkLookup: Task<Void, Never>?
    @ObservationIgnored private var artCache: [ArtworkTrack: NSImage] = [:]
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var launchedAt = Date()

    /// Something is loaded in a player, even when the page didn't share a title (some video sites
    /// only report the app, a duration and the position).
    var hasTrack: Bool { !title.isEmpty || (!bundleID.isEmpty && duration > 0) }
    var displayTitle: String { title.isEmpty ? "\(appName.isEmpty ? "Unknown" : appName) media" : title }
    var subtitle: String {
        if !artist.isEmpty { return artist }
        return title.isEmpty ? "No title from this page" : appName
    }
    var trackIdentity: String { "\(title)|\(artist)" }

    func elapsed(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        let value = elapsedBase + (isPlaying ? date.timeIntervalSince(elapsedStamp) : 0)
        return min(max(value, 0), duration)
    }

    // MARK: Helper process

    func start() {
        stopped = false
        launchHelper()
    }

    func stop() {
        stopped = true
        artworkLookup?.cancel()
        process?.terminate()
        process = nil
    }

    private func launchHelper() {
        guard !stopped else { return }
        let script = Self.writeScript(named: "nowplaying.js", contents: Self.watchScript)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-l", "JavaScript", script.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        let errors = Pipe()
        proc.standardError = errors
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.consume(data) } }
        }
        proc.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.helperExited(status: status, stderr: stderr) }
            }
        }
        do {
            try proc.run()
            process = proc
            launchedAt = Date()
        } catch {
            NSLog("NotchNest: couldn't start now-playing helper: \(error)")
        }
    }

    private func helperExited(status: Int32, stderr: String) {
        process = nil
        buffer.removeAll()
        guard !stopped else { return }
        let uptime = Date().timeIntervalSince(launchedAt)
        if uptime < 5 {
            let reason = stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)
            ActivityLog.note("now-playing helper died after \(Int(uptime))s (status \(status)): \(reason)")
        }
        // The helper exits on its own every 10 minutes; retry sooner if it died right away.
        let delay: TimeInterval = uptime < 5 ? 3 : 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.launchHelper() }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                apply(object)
            }
        }
    }

    private func apply(_ o: [String: Any]) {
        title = o["title"] as? String ?? ""
        artist = o["artist"] as? String ?? ""
        album = o["album"] as? String ?? ""
        appName = o["app"] as? String ?? ""
        let playing = o["playing"] as? Bool ?? false
        let playingApp = o["bundle"] as? String ?? ""
        if playing {
            let resumedAfterBreak = !isPlaying && (pausedAt.map { Date().timeIntervalSince($0) > 10 } ?? true)
            if resumedAfterBreak || playingApp != bundleID { playSession += 1 }
            pausedAt = nil
        } else if isPlaying {
            pausedAt = Date()
        }
        isPlaying = playing
        duration = o["duration"] as? Double ?? 0
        elapsedBase = o["elapsed"] as? Double ?? 0
        let stamp = o["timestamp"] as? Double ?? 0
        elapsedStamp = stamp > 0 ? Date(timeIntervalSince1970: stamp) : Date()

        let bundle = o["bundle"] as? String ?? ""
        if bundle != bundleID {
            bundleID = bundle
            appIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            if artwork == nil { accent = appIcon?.notchAccent ?? .white }
        }

        let track = ArtworkTrack(title: title, artist: artist, album: album, bundle: bundle)
        let playerHasArtwork = o["hasArtwork"] as? Bool ?? false
        let shouldUpdateArtwork = track != artworkTrack || (!playerHasArtwork && hasPlayerArtwork) || o["art"] != nil
        artworkTrack = track
        guard shouldUpdateArtwork else { return }
        artworkLookup?.cancel()

        if let base64 = o["art"] as? String, let data = Data(base64Encoded: base64),
           let image = NSImage(data: data), image.isValid {
            hasPlayerArtwork = true
            artwork = image
            accent = image.notchAccent
        } else {
            hasPlayerArtwork = false
            artwork = nil
            accent = appIcon?.notchAccent ?? .white
            if !track.title.isEmpty, !track.artist.isEmpty {
                artworkLookup = Task { await lookUpArtwork(for: track) }
            }
        }
    }

    private func lookUpArtwork(for track: ArtworkTrack) async {
        if track.bundle == "com.spotify.client",
           let url = await spotifyArtworkURL(for: track),
           !Task.isCancelled,
           let image = await downloadArtwork(from: url) {
            setFallbackArtwork(image, for: track)
            return
        }
        guard !Task.isCancelled else { return }

        if let cached = artCache[track] {
            setFallbackArtwork(cached, for: track)
        } else if let url = await catalogArtworkURL(for: track),
                  !Task.isCancelled,
                  let image = await downloadArtwork(from: url) {
            artCache[track] = image
            setFallbackArtwork(image, for: track)
        }
    }

    private func setFallbackArtwork(_ image: NSImage, for track: ArtworkTrack) {
        guard !Task.isCancelled, artworkTrack == track, !hasPlayerArtwork else { return }
        artwork = image
        accent = image.notchAccent
    }

    private func downloadArtwork(from url: URL) async -> NSImage? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }

    private func spotifyArtworkURL(for track: ArtworkTrack) async -> URL? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: track.bundle).isEmpty else { return nil }
        let fields = await Task.detached(priority: .utility) { Self.readSpotifyArtwork() }.value
        // MediaRemote and Spotify are sampled separately. Only accept the URL for the same track.
        guard fields.count == 4,
              Self.artworkName(fields[0]) == Self.artworkName(track.title),
              Self.artworkName(fields[1]) == Self.artworkName(track.artist),
              track.album.isEmpty || Self.artworkName(fields[2]) == Self.artworkName(track.album),
              let url = URL(string: fields[3]), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private nonisolated static func readSpotifyArtwork() -> [String] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", """
            if application id "com.spotify.client" is not running then return ""
            with timeout of 5 seconds
                tell application id "com.spotify.client"
                    set firstID to id of current track
                    tell current track
                        set trackName to name
                        set trackArtist to artist
                        set trackAlbum to album
                        set coverURL to artwork url
                    end tell
                    if coverURL is missing value then return ""
                    if firstID is not (id of current track) then return ""
                    return trackName & linefeed & trackArtist & linefeed & trackAlbum & linefeed & coverURL
                end tell
            end timeout
            """]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
            .components(separatedBy: .newlines)
    }

    /// Use the iTunes catalog only when its track metadata matches the player's.
    private func catalogArtworkURL(for track: ArtworkTrack) async -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: "\(track.artist) \(track.title) \(track.album)"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        guard let url = components.url else { return nil }
        guard let search = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: search.0) as? [String: Any],
              let results = json["results"] as? [[String: Any]], !results.isEmpty else { return nil }
        let title = Self.artworkName(track.title)
        let artist = Self.artworkName(track.artist)
        let album = Self.artworkName(track.album)
        let matches = results.filter {
            Self.artworkName($0["trackName"] as? String ?? "") == title &&
            Self.artworkName($0["artistName"] as? String ?? "") == artist
        }
        let albums = Set(matches.map { Self.artworkName($0["collectionName"] as? String ?? "") })
        // When the player omits the album, skip ambiguous releases of the same song.
        let matchingAlbum = album.isEmpty && albums.count == 1 ? albums.first : album
        guard let matchingAlbum, !matchingAlbum.isEmpty,
              let best = matches.first(where: {
                  Self.artworkName($0["collectionName"] as? String ?? "") == matchingAlbum
              }),
              let small = best["artworkUrl100"] as? String else { return nil }
        return URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
    }

    private static func artworkName(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    // MARK: Commands

    func togglePlayPause() {
        elapsedBase = elapsed(at: Date())
        elapsedStamp = Date()
        isPlaying.toggle()
        if !isPlaying { pausedAt = Date() }
        sendCommand(2)
    }

    func next() { sendCommand(4) }
    func previous() { sendCommand(5) }

    func seek(to seconds: Double) {
        elapsedBase = seconds
        elapsedStamp = Date()
        runOneShot("ObjC.bindFunction('MRMediaRemoteSetElapsedTime',['void',['double']]);$.MRMediaRemoteSetElapsedTime(\(seconds))")
    }

    func openPlayerApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// MRMediaRemoteCommand: 0 play, 1 pause, 2 toggle, 3 stop, 4 next, 5 previous.
    private func sendCommand(_ command: Int) {
        runOneShot("ObjC.bindFunction('MRMediaRemoteSendCommand',['bool',['int','id']]);$.MRMediaRemoteSendCommand(\(command),$.NSDictionary.dictionary)")
    }

    private func runOneShot(_ body: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // MediaRemote sends over XPC asynchronously; exiting right away drops the command.
        proc.arguments = ["-l", "JavaScript", "-e", Self.loadFramework + body + ";delay(0.4)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    // MARK: Scripts

    private static let loadFramework =
        "ObjC.import('Foundation');$.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;"

    private static func writeScript(named name: String, contents: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchNest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try? contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static let watchScript = """
    ObjC.import('Foundation')
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load
    const R = $.NSClassFromString('MRNowPlayingRequest')
    const out = $.NSFileHandle.fileHandleWithStandardOutput
    const K = 'kMRMediaRemoteNowPlayingInfo'
    const isNil = v => v === undefined || v === null || v.isNil()
    const str = v => { if (isNil(v)) return ''; const u = ObjC.unwrap(v); return u == null ? '' : String(u) }
    const num = v => { if (isNil(v)) return 0; const n = Number(ObjC.unwrap(v)); return isFinite(n) ? n : 0 }

    function snapshot() {
      const o = { title: '', artist: '', album: '', app: '', bundle: '', playing: false,
                  duration: 0, elapsed: 0, timestamp: 0, hasArtwork: false }
      let art = null
      const item = R.localNowPlayingItem
      if (!isNil(item)) {
        const info = item.nowPlayingInfo
        if (!isNil(info)) {
          o.title = str(info.valueForKey(K + 'Title'))
          o.artist = str(info.valueForKey(K + 'Artist'))
          o.album = str(info.valueForKey(K + 'Album'))
          o.duration = num(info.valueForKey(K + 'Duration'))
          o.elapsed = num(info.valueForKey(K + 'ElapsedTime'))
          const ts = info.valueForKey(K + 'Timestamp')
          if (!isNil(ts)) o.timestamp = ts.timeIntervalSince1970
          const data = info.valueForKey(K + 'ArtworkData')
          if (!isNil(data) && data.length > 0) { art = data; o.hasArtwork = true }
        }
      }
      const path = R.localNowPlayingPlayerPath
      if (!isNil(path)) {
        const client = path.client
        if (!isNil(client)) { o.app = str(client.displayName); o.bundle = str(client.bundleIdentifier) }
      }
      o.playing = R.localIsPlaying === true
      return [o, art]
    }

    ObjC.bindFunction('getppid', ['int', []])
    let last = '', lastTrack = '', lastArt = null
    const started = Date.now()
    // Exit after 10 minutes (the app restarts us) or as soon as the app is gone.
    while (Date.now() - started < 10 * 60 * 1000 && $.getppid() !== 1) {
      try {
        const [o, art] = snapshot()
        const track = JSON.stringify([o.bundle, o.title, o.artist, o.album])
        const artChanged = art ? !lastArt || !art.isEqualToData(lastArt) : lastArt !== null
        const line = JSON.stringify(o)
        if (line !== last || artChanged) {
          if (art && (artChanged || track !== lastTrack)) o.art = ObjC.unwrap(art.base64EncodedStringWithOptions(0))
          last = line
          lastTrack = track
          lastArt = art
          out.writeData($(JSON.stringify(o) + '\\n').dataUsingEncoding($.NSUTF8StringEncoding))
        }
      } catch (e) {
        // A transient MediaRemote read failure leaves the last valid snapshot in place.
      }
      delay(0.5)
    }
    """
}
