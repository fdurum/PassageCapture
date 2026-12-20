// swift-tools-version:5.9
// Builds the app's pure logic (Reflow, Dewarp + Models) as a library so it can be unit tested
// from the command line with `swift test`, on macOS or Linux. The Xcode app project is unaffected.
import PackageDescription

let package = Package(
    name: "PassageCaptureCore",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "PassageCaptureCore",
            path: "PassageCapture",
            exclude: ["AppState.swift", "ContentView.swift", "ContinuityCameraImport.swift", "HighlightsPanel.swift",
                      "OCREngine.swift", "OCREngine+Dewarp.swift", "PageImageView.swift", "PassageCaptureApp.swift", "ReflowTextView.swift"],
            sources: ["Models.swift", "Reflow.swift", "Dewarp.swift", "SwipeSelection.swift"]
        ),
        .testTarget(
            name: "ReflowTests",
            dependencies: ["PassageCaptureCore"],
            path: "Tests/ReflowTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "DewarpTests",
            dependencies: ["PassageCaptureCore"],
            path: "Tests/DewarpTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
