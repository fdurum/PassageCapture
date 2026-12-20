import SwiftUI
import Observation
import AppKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppState {

    // Photo and recognition
    var image: CGImage?
    var imageName = ""
    var lines: [OCRLine] = []
    var columns: [Reflow.Column] = []
    var selectedColumnIndex: Int?
    var result = ReflowResult.empty
    /// Bumped whenever `result` is rebuilt, so the text view knows to replace its contents.
    var resultVersion = 0
    var isRecognizing = false
    var recognitionProgress = 0.0
    var lastRecognitionSeconds: Double?
    var errorMessage: String?
    var useLanguageCorrection = true { didSet { if oldValue != useLanguageCorrection { rerun() } } }

    // Selection and editing
    var selectedText = ""
    var selectedLineIDs: Set<Int> = []
    var textWasEdited = false

    // Highlights
    var highlights: [Highlight] = [] { didSet { saveHighlights() } }
    var book = ""
    var page = ""
    var showHighlights = true
    var showImporter = false

    init() { loadHighlights() }

    // MARK: Loading

    func load(data: Data, name: String) {
        guard let cg = OCREngine.loadImage(from: data) else {
            errorMessage = "Couldn't read that image."
            return
        }
        image = cg
        imageName = name
        lines = []
        columns = []
        selectedColumnIndex = nil
        result = .empty
        resultVersion += 1
        selectedText = ""
        selectedLineIDs = []
        errorMessage = nil
        rerun()
    }

    func load(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            load(data: try Data(contentsOf: url), name: url.lastPathComponent)
        } catch {
            errorMessage = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func pasteImage() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first {
            load(url: url)
        } else if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            load(data: tiff, name: "Pasted image")
        } else {
            errorMessage = "There's no image on the clipboard."
        }
    }

    private func rerun() {
        guard let image else { return }
        isRecognizing = true
        recognitionProgress = 0
        lastRecognitionSeconds = nil
        let correction = useLanguageCorrection
        Task {
            let started = Date()
            do {
                let found = try await OCREngine.recognize(image, languageCorrection: correction) { fraction in
                    Task { @MainActor in self.recognitionProgress = fraction }
                }
                self.lastRecognitionSeconds = Date().timeIntervalSince(started)
                print("Vision: \(found.count) lines in \(String(format: "%.2f", self.lastRecognitionSeconds ?? 0)) s, image \(image.width)×\(image.height)")
                self.lines = found
                self.columns = Reflow.columns(from: found)
                self.selectedColumnIndex = Reflow.mainColumnIndex(self.columns)
                self.rebuild()
            } catch {
                self.errorMessage = "Text recognition failed: \(error.localizedDescription)"
            }
            self.isRecognizing = false
        }
    }

    // MARK: Reflow

    func selectColumn(containing lineID: Int) {
        guard let index = columns.firstIndex(where: { $0.contains(lineID: lineID) }),
              index != selectedColumnIndex else { return }
        selectedColumnIndex = index
        rebuild()
    }

    private func rebuild() {
        if let i = selectedColumnIndex, columns.indices.contains(i) {
            result = Reflow.reflow(columns[i])
        } else {
            result = .empty
        }
        resultVersion += 1
        textWasEdited = false
        selectedText = ""
        selectedLineIDs = []
    }

    var columnLineIDs: Set<Int> { Set(result.lineIDsInOrder) }

    var lowConfidenceLineIDs: Set<Int> {
        Set(lines.filter { $0.confidence < Reflow.lowConfidenceThreshold }.map(\.id))
    }

    func selectionChanged(range: NSRange, text: String) {
        selectedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !textWasEdited, range.length > 0 else { selectedLineIDs = []; return }
        selectedLineIDs = Set(result.lineRanges.compactMap { id, r in
            NSIntersectionRange(r, range).length > 0 ? id : nil
        })
    }

    func textEdited() {
        textWasEdited = true
        selectedLineIDs = []
    }

    // MARK: Highlights

    func saveHighlight() {
        guard !selectedText.isEmpty else { return }
        highlights.insert(Highlight(text: selectedText,
                                    book: book.trimmingCharacters(in: .whitespaces),
                                    page: page.trimmingCharacters(in: .whitespaces),
                                    created: .now,
                                    source: imageName), at: 0)
    }

    func delete(_ highlight: Highlight) {
        highlights.removeAll { $0.id == highlight.id }
    }

    func markdown(for items: [Highlight]? = nil) -> String {
        let items = items ?? highlights
        let grouped = Dictionary(grouping: items.reversed()) { $0.book.isEmpty ? "Untitled" : $0.book }
        var out = ""
        for book in grouped.keys.sorted() {
            out += "## \(book)\n\n"
            for h in grouped[book] ?? [] {
                out += h.text.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n") + "\n"
                var meta: [String] = []
                if !h.page.isEmpty { meta.append("p. \(h.page)") }
                meta.append(h.created.formatted(date: .abbreviated, time: .omitted))
                out += ">\n> — \(meta.joined(separator: ", "))\n\n"
            }
        }
        return out
    }

    func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    func exportMarkdown() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Highlights.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try markdown().write(to: url, atomically: true, encoding: .utf8) }
        catch { errorMessage = "Export failed: \(error.localizedDescription)" }
    }

    // MARK: Local storage (~/Library/Application Support/PassageCapture)

    private var storeURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PassageCapture", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("highlights.json")
    }

    private func loadHighlights() {
        guard let url = storeURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Highlight].self, from: data) else { return }
        highlights = saved
    }

    private func saveHighlights() {
        guard let url = storeURL, let data = try? JSONEncoder().encode(highlights) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
