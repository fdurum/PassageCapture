import SwiftUI

@main
struct PassageCaptureApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(state)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Photo…") { state.showImporter = true }
                    .keyboardShortcut("o")
                Button("Paste Photo") { state.pasteImage() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            ImportFromDevicesCommands()
        }
    }
}
