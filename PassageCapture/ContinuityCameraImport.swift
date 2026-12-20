import SwiftUI
import UniformTypeIdentifiers

/// Lets File ▸ Import from iPhone ▸ Take Photo (Continuity Camera) send a photo straight into the app.
/// The photo travels from your iPhone to your Mac directly; nothing goes through this app's servers (there are none).
struct ImportedPhoto: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            ImportedPhoto(data: data)
        }
    }
}

struct ContinuityCameraImport: ViewModifier {
    @Environment(AppState.self) private var state

    func body(content: Content) -> some View {
        content.importableFromServices(for: ImportedPhoto.self) { photos in
            guard let photo = photos.first else { return false }
            state.load(data: photo.data, name: "iPhone photo")
            return true
        }
    }
}
