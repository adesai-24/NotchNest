import AppKit
import IOKit.ps

/// Internal battery level and power state, updated by IOKit power-source notifications.
@Observable @MainActor
final class BatteryMonitor {
    private(set) var percent = 100
    private(set) var isCharging = false
    private(set) var pluggedIn = false
    private(set) var hasBattery = false
    @ObservationIgnored var onPlugIn: () -> Void = {}
    @ObservationIgnored private var source: CFRunLoopSource?

    func start() {
        update(initial: true)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.update(initial: false) }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            self.source = source
        }
    }

    private(set) var changingPowerMode = false

    func setLowPowerMode(_ enabled: Bool) {
        guard hasBattery, !changingPowerMode else { return }
        changingPowerMode = true
        let source = pluggedIn ? "-c" : "-b"
        let value = enabled ? "1" : "0"
        Task {
            defer { changingPowerMode = false }
            let status = await Task.detached {
                // Macs with High Power Mode expose the three-state powermode setting.
                let command = "key=lowpowermode; if /usr/bin/pmset -g | /usr/bin/grep -Eq '^[[:space:]]*powermode[[:space:]]'; then key=powermode; fi; /usr/bin/pmset \(source) $key \(value)"
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "try", "-e", "do shell script \"\(command)\" with administrator privileges",
                                     "-e", "on error number -128", "-e", "return", "-e", "end try"]
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus
                } catch { return Int32(-1) }
            }.value
            if status != 0 {
                let alert = NSAlert()
                alert.messageText = "Couldn’t change Low Power Mode"
                alert.informativeText = "Check the power mode options for your Mac in System Settings → Battery."
                alert.runModal()
            }
        }
    }

    private func update(initial: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  desc["Type"] as? String == "InternalBattery" else { continue }
            hasBattery = true
            let current = desc["Current Capacity"] as? Int ?? 0
            let max = desc["Max Capacity"] as? Int ?? 100
            percent = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
            isCharging = desc["Is Charging"] as? Bool ?? false
            let plugged = desc["Power Source State"] as? String == "AC Power"
            if plugged && !pluggedIn && !initial { onPlugIn() }
            pluggedIn = plugged
        }
    }
}
