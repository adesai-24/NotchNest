import SwiftUI

struct NotesView: View {
    private struct Note: Codable, Identifiable {
        let id: UUID
        var text: String

        var title: String {
            text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) } ?? "Untitled"
        }
    }

    let requestKeyboard: () -> Void
    let close: () -> Void
    @AppStorage(Prefs.notes) private var storedNotes = Data()
    @State private var selection: UUID?
    @FocusState private var editorFocused: Bool

    private var notes: [Note] {
        (try? JSONDecoder().decode([Note].self, from: storedNotes)) ?? []
    }

    private var text: Binding<String> {
        Binding {
            notes.first { $0.id == selection }?.text ?? ""
        } set: { newText in
            var updated = notes
            if let index = updated.firstIndex(where: { $0.id == selection }) {
                updated[index].text = newText
            } else if !newText.isEmpty {
                let note = Note(id: UUID(), text: newText)
                updated.insert(note, at: 0)
                selection = note.id
            }
            if let data = try? JSONEncoder().encode(updated) { storedNotes = data }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    selection = nil
                    focusEditor()
                } label: {
                    Label("New note", systemImage: "square.and.pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("Saved notes")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if notes.isEmpty {
                    Text("No saved notes")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(notes) { note in
                            Button {
                                selection = note.id
                                focusEditor()
                            } label: {
                                Text(note.title)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(5)
                                    .background(Color.white.opacity(selection == note.id ? 0.14 : 0),
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .font(.system(size: 12))
            .frame(width: 150)

            ZStack(alignment: .topLeading) {
                TextEditor(text: text)
                    .focused($editorFocused)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Note")
                if text.wrappedValue.isEmpty {
                    Text("Write a note…")
                        .foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 12))
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .onAppear(perform: focusEditor)
        .onExitCommand(perform: close)
    }

    private func focusEditor() {
        requestKeyboard()
        DispatchQueue.main.async { editorFocused = true }
    }
}
