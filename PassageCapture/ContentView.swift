import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var showBoxes = true
    @State private var mode: TextMode = .reflowed
    @State private var dropTargeted = false

    enum TextMode: String, CaseIterable, Identifiable {
        case reflowed = "Reflowed", raw = "Raw lines"
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var state = state

        HSplitView {
            photoPane
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            textPane
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 1000, minHeight: 650)
        .navigationTitle(state.imageName.isEmpty ? "Passage Capture" : state.imageName)
        .toolbar {
            ToolbarItemGroup {
                Button { state.showImporter = true } label: { Label("Open Photo", systemImage: "photo.badge.plus") }
                    .help("Open a photo of a book page (⌘O)")
                Toggle(isOn: $showBoxes) { Label("Line Boxes", systemImage: "rectangle.dashed") }
                    .help("Show Vision's line boxes on the photo")
                Toggle(isOn: $state.useLanguageCorrection) { Label("Language Correction", systemImage: "character.book.closed") }
                    .help("Let Vision fix likely misreadings using a language model (re-runs recognition)")
                Toggle(isOn: $state.flattenPages) { Label("Straighten Pages", systemImage: "book.pages") }
                    .help("Straighten curved or skewed pages using the text lines, then read them again (re-runs recognition)")
                Toggle(isOn: $state.showFlattened) { Label("Show Straightened Page", systemImage: "eye") }
                    .help("Show the straightened page that was read, instead of the photo")
                    .disabled(state.flattenedImage == nil)
                Toggle(isOn: $state.showHighlights) { Label("Highlights", systemImage: "highlighter") }
                    .help("Show saved highlights")
            }
        }
        .inspector(isPresented: $state.showHighlights) {
            HighlightsPanel()
                .inspectorColumnWidth(min: 260, ideal: 320, max: 480)
        }
        .fileImporter(isPresented: $state.showImporter, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { state.load(url: url) }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: handleDrop)
        .modifier(ContinuityCameraImport())
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.errorMessage ?? "")
        }
    }

    // MARK: Photo

    private var photoPane: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if state.image == nil {
                emptyState
            } else {
                PageImageView(showBoxes: showBoxes).padding(12)
            }
            if state.isRecognizing {
                ProgressView("Recognising text…", value: state.recognitionProgress)
                    .frame(width: 220)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .padding(8)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.pages").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Add a photo of a book page").font(.title2)
            Text("Drag it here, open it with ⌘O, paste it with ⇧⌘V,\nor take one with your iPhone: File ▸ Import from iPhone.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Photo…") { state.showImporter = true }
                .controlSize(.large)
        }
        .padding()
    }

    // MARK: Text

    private var textPane: some View {
        @Bindable var state = state
        return VStack(spacing: 0) {
            HStack {
                Picker("View", selection: $mode) {
                    ForEach(TextMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)

            Divider()

            Group {
                switch mode {
                case .reflowed:
                    ReflowTextView(result: state.result,
                                   version: state.resultVersion,
                                   selectionRequest: state.requestedSelection,
                                   selectionRequestVersion: state.selectionRequestVersion,
                                   onSelectionChange: { range, text in state.selectionChanged(range: range, text: text) },
                                   onEdit: { state.textEdited() })
                case .raw:
                    RawLinesView()
                }
            }
            .frame(maxHeight: .infinity)
            // A swipe on the photo selects text, so show the reflowed text it selects.
            .onChange(of: state.selectionRequestVersion) { mode = .reflowed }

            Divider()

            HStack(spacing: 8) {
                TextField("Book", text: $state.book).frame(minWidth: 140)
                TextField("Page", text: $state.page).frame(width: 60)
                Spacer()
                Button {
                    state.saveHighlight()
                } label: {
                    Label("Save Highlight", systemImage: "highlighter")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(state.selectedText.isEmpty)
                .help("Select text above, then save it (⌘↩)")
            }
            .textFieldStyle(.roundedBorder)
            .padding(10)
        }
    }

    private var statusLine: String {
        guard state.image != nil, !state.isRecognizing else { return "" }
        var parts = ["\(state.result.lineIDsInOrder.count) lines on this page"]
        if let secs = state.lastRecognitionSeconds { parts.append(String(format: "read in %.1f s", secs)) }
        if let secs = state.lastFlattenSeconds { parts.append(String(format: "page straightened (+%.1f s)", secs)) }
        if !state.result.lowConfidenceRanges.isEmpty { parts.append("\(state.result.lowConfidenceRanges.count) uncertain") }
        if !state.result.hyphenJoinRanges.isEmpty { parts.append("\(state.result.hyphenJoinRanges.count) hyphen joins") }
        if state.columns.count > 1 { parts.append("click a grey box to switch page") }
        if state.textWasEdited { parts.append("edited — photo links paused") }
        return parts.joined(separator: " · ")
    }

    // MARK: Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in state.load(url: url) }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in state.load(data: data, name: "Dropped image") }
            }
            return true
        }
        return false
    }
}

/// The recognised lines exactly as Vision returned them, for comparison with the reflowed text.
struct RawLinesView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let order = state.result.lineIDsInOrder
        let byID = Dictionary(uniqueKeysWithValues: state.lines.map { ($0.id, $0) })
        List(order, id: \.self) { id in
            if let line = byID[id] {
                HStack(alignment: .firstTextBaseline) {
                    Text(line.text).textSelection(.enabled)
                    Spacer()
                    Text(line.confidence, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(line.confidence < Reflow.lowConfidenceThreshold ? Color.orange : Color.secondary)
                }
            }
        }
    }
}
