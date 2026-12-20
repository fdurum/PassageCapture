# Passage Capture (proof of concept)

A small Mac app for testing the reading-log idea: take a photo of a book page, let Apple's Vision framework read it on your Mac, then select the passage you want and save it as a highlight.

Everything stays on your Mac. The app makes no network requests, and highlights are saved to
`~/Library/Application Support/PassageCapture/highlights.json`.

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 16 or later (the project uses Xcode 16's folder-based project format)

## Build and run

1. Open `PassageCapture.xcodeproj`.
2. Choose **My Mac** as the run destination and press **⌘R**.

Signing is set to "Sign to Run Locally", so you don't need a developer account. If Xcode asks for a team, choose your personal team or **None** under *Signing & Capabilities*.

## Using it

1. **Add a photo** of a book page. You can drag it onto the window, open it (⌘O), paste it (⇧⌘V), or take one with your iPhone via **File ▸ Import from iPhone ▸ Take Photo**.
2. Vision reads the photo. Its line boxes are drawn on the photo:
   - **Blue**: lines on the page being reflowed.
   - **Grey, dashed**: lines on the other page. Click one to switch to that page.
   - **Orange**: low confidence.
3. The right-hand pane shows the page as **reflowed text**: line breaks removed, split words rejoined, paragraphs rebuilt.
   - An **orange background** means Vision wasn't sure about that line.
   - A **purple dotted underline** means a line-end hyphen was removed. Put it back if the word really is hyphenated (for example, "Cross-roads").
   - You can type into the text to fix mistakes before saving.
4. **Select a passage.** The matching lines light up yellow on the photo.
5. Fill in **Book** and **Page** if you like, then press **⌘↩** to save the highlight.
6. Highlights appear in the right-hand panel. Use the share button to copy them all as Markdown or export a `.md` file.

The **Raw lines** tab shows exactly what Vision returned, with a confidence score for each line, so you can compare it with the reflowed version.

## How the reflow works (`Reflow.swift`)

- **Pages:** lines are grouped into columns by horizontal overlap. The column with the most text is chosen by default.
- **Rows:** pieces of text that sit side by side on the same line are merged.
- **Paragraph breaks** are inferred from:
  - extra vertical space,
  - a change in font size,
  - a first-line indent compared with the neighbouring lines (this copes with curved pages better than a fixed left margin),
  - a short line ending a sentence,
  - centered headings.
- **Hyphens:** a line ending in `-` followed by a lowercase letter is joined, and the join is flagged for checking.

All thresholds are expressed in multiples of the typical line height, so they work at any photo resolution.

## Notes

- This was written without access to a Mac, so it hasn't been compiled yet. If Xcode reports an error, it is most likely in `ContinuityCameraImport.swift`, which uses the least common APIs. You can delete that file, and the `.modifier(ContinuityCameraImport())` line in `ContentView.swift`, without affecting anything else.
- Photos are scaled to 2560 px on the long side before recognition, and the language is set to English (`OCREngine.swift`). Both choices are for speed: add more languages there if you need them. Each run prints its timing to the Xcode console and shows it in the status line.
- It uses `VNRecognizeTextRequest` (the long-standing Vision API). Switching to the newer Swift-native `RecognizeTextRequest` only means changing `OCREngine.swift`.
- The app isn't sandboxed, which keeps file access simple for a test build. Turn on App Sandbox (with user-selected file access) before distributing it.
