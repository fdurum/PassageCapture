import SwiftUI

struct HighlightsPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Highlights").font(.headline)
                Spacer()
                Menu {
                    Button("Copy All as Markdown") { state.copyToPasteboard(state.markdown()) }
                    Button("Export Markdown…") { state.exportMarkdown() }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                .disabled(state.highlights.isEmpty)
            }
            .padding(10)

            Divider()

            if state.highlights.isEmpty {
                ContentUnavailableView("No highlights yet",
                                       systemImage: "highlighter",
                                       description: Text("Select a passage in the text and press ⌘↩."))
            } else {
                List(state.highlights) { h in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(h.text).lineLimit(6)
                        Text(caption(for: h)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button("Copy") { state.copyToPasteboard(h.text) }
                        Button("Copy as Markdown") { state.copyToPasteboard(state.markdown(for: [h])) }
                        Divider()
                        Button("Delete", role: .destructive) { state.delete(h) }
                    }
                }
            }
        }
    }

    private func caption(for h: Highlight) -> String {
        var parts: [String] = []
        if !h.book.isEmpty { parts.append(h.book) }
        if !h.page.isEmpty { parts.append("p. \(h.page)") }
        parts.append(h.created.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }
}
