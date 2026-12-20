import SwiftUI
import Observation
import AppKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppState {

    // Photo and recognition
    var image: CGImage?
    /// The same photo at up to 4096 px, used only to draw the straightened page sharply.
    private var originalImage: CGImage?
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
    /// How long straightening the page took (fitting, resampling and the second Vision pass), or nil if
    /// the page was flat enough to read as it was.
    var lastFlattenSeconds: Double?
    /// The straightened page Vision read on its second pass, if there was one.
    var flattenedImage: CGImage?
    var showFlattened = false
    /// Straighten curved or skewed pages before reading them.
    var flattenPages = true { didSet { if oldValue != flattenPages { rerun() } } }
    var errorMessage: String?
    var useLanguageCorrection = true { didSet { if oldValue != useLanguageCorrection { rerun() } } }

    // Selection and editing
    var selectedText = ""
    var selectedLineIDs: Set<Int> = []
    /// For each selected line, the part of it the selection covers (fractions along the line), so the
    /// photo highlights just those words.
    var selectedSpans: [Int: ClosedRange<CGFloat>] = [:]
    /// A selection the photo asks the text pane to make, after a swipe across the lines.
    /// The version is bumped on every request so the text view knows to apply it.
    var requestedSelection: NSRange?
    var selectionRequestVersion = 0
    private var swipeEnd: SwipeSelection.Spot?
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
        // A new photo is usually a different page, maybe of a different book: start the fields empty.
        book = ""
        page = ""
        originalImage = OCREngine.loadImage(from: data, maxPixelSize: 4096)
        flattenedImage = nil
        imageName = name
        lines = []
        columns = []
        selectedColumnIndex = nil
        result = .empty
        resultVersion += 1
        selectedText = ""
        selectedLineIDs = []
        selectedSpans = [:]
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
        lastFlattenSeconds = nil
        flattenedImage = nil
        let correction = useLanguageCorrection
        let original = originalImage
        let flatten = flattenPages
        Task {
            do {
                let page = try await OCREngine.recognizePage(image, original: original, languageCorrection: correction, flatten: flatten) { fraction in
                    Task { @MainActor in self.recognitionProgress = fraction }
                }
                let found = page.lines
                let t = page.timing
                self.lastRecognitionSeconds = t.total
                self.flattenedImage = page.flattenedImage
                self.lastFlattenSeconds = page.flattenedImage == nil ? nil : t.dewarp + t.secondPass
                print(String(format: "Vision: %d lines in %.2f s (first pass %.2f s, dewarp %.3f s, second pass %.2f s), image %d×%d",
                             found.count, t.total, t.firstPass, t.dewarp, t.secondPass, image.width, image.height))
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
        selectedSpans = [:]
    }

    var columnLineIDs: Set<Int> { Set(result.lineIDsInOrder) }

    var lowConfidenceLineIDs: Set<Int> {
        Set(lines.filter { $0.confidence < Reflow.lowConfidenceThreshold }.map(\.id))
    }

    func selectionChanged(range: NSRange, text: String) {
        selectedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !textWasEdited, range.length > 0 else { selectedLineIDs = []; selectedSpans = [:]; return }
        var spans: [Int: ClosedRange<CGFloat>] = [:]
        for (id, r) in result.lineRanges {
            let overlap = NSIntersectionRange(r, range)
            guard overlap.length > 0 else { continue }
            // The line's text sits at r in the reflowed text (less a removed line-end hyphen). When a
            // printed line was split into pieces the offsets don't line up, so highlight it whole.
            if let line = lines.first(where: { $0.id == id }),
               abs((line.text as NSString).length - r.length) <= 1 {
                let lo = overlap.location - r.location
                let span = line.span(ofCharacters: lo, lo + overlap.length)
                spans[id] = span.start...max(span.start, span.end)
            } else {
                spans[id] = 0...1
            }
        }
        selectedSpans = spans
        selectedLineIDs = Set(spans.keys)
    }

    // MARK: Swipe to highlight

    /// Called as the user drags across the photo (points in photo pixels). Selects the passage from the
    /// word where the drag started to the word under the pointer now, like a highlighter.
    func swipeChanged(from start: CGPoint, to current: CGPoint) {
        guard !textWasEdited else { return }
        let pageIDs = columnLineIDs
        let pageLines = lines.filter { pageIDs.contains($0.id) }
        guard let a = SwipeSelection.spot(at: start, in: pageLines) else { return }
        // Between lines (or past the text) keep the last line the pointer was on.
        if let b = SwipeSelection.spot(at: current, in: pageLines) { swipeEnd = b }
        guard let b = swipeEnd, let range = SwipeSelection.range(from: a, to: b, in: result, lines: pageLines) else { return }
        guard range != requestedSelection else { return }
        requestedSelection = range
        selectionRequestVersion += 1
    }

    func swipeEnded() {
        swipeEnd = nil
    }

    func textEdited() {
        textWasEdited = true
        selectedLineIDs = []
        selectedSpans = [:]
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
