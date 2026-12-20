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
4. **Select a passage.** Either drag across the printed lines on the photo, like a highlighter (it starts and stops on whole words, and selects every line in between), or select text in the right-hand pane. The matching lines light up yellow on the photo and the passage is selected in the text, ready to check and save.
5. Fill in **Book** and **Page** if you like, then press **⌘↩** to save the highlight.
6. Highlights appear in the right-hand panel. Use the share button to copy them all as Markdown or export a `.md` file.

**Curved pages are straightened automatically.** When the lines on the page bend or fan out, the app straightens the page and reads it a second time; the status line then says "page straightened" and how long that added. The **Show Straightened Page** toolbar button shows the image Vision read the second time, and **Straighten Pages** turns the feature off.

The **Raw lines** tab shows exactly what Vision returned, with a confidence score for each line, so you can compare it with the reflowed version.

## How the reflow works (`Reflow.swift`)

- **Pages:** lines are grouped into columns by horizontal overlap. The column with the most text is chosen by default.
- **Line slant:** `OCREngine` keeps each line's four corners (`OCRLine.quad`) as well as its upright box. On a tilted or curved page the upright box is much taller than the text, so Reflow measures everything along each line's own slant instead: the true text height, the spacing between lines and where each line starts and ends. This works on any part of a page, because it doesn't need to find the page's outline.
- **Rows:** lines are put in reading order by comparing neighbours along their slant, and pieces of text that sit side by side on the same line are merged.
- **Paragraph breaks** are inferred from:
  - extra space between lines, compared with the page's usual line spacing,
  - a change in font size,
  - a first-line indent compared with the neighbouring lines (this copes with a drifting left edge),
  - a short line ending a sentence, compared with the right margin of nearby lines,
  - centered headings,
  - a line opening with a dialogue dash (—) after a finished sentence, as in Spanish dialogue,
  - line ends cut off by the edge of the photo, which are kept as separate pieces rather than glued onto the line before.
- **Hyphens:** a line ending in `-` followed by a lowercase letter is joined, and the join is flagged for checking. If the same page prints the word with a hyphen mid-line (for example "cross-roads"), the hyphen is kept.
- **Suspect characters:** a stray accented letter in front of a capital (for example "ạThe", usually a misread quote mark) is flagged like a low-confidence line.

All thresholds are expressed in multiples of the local text height, so they work at any photo resolution and with perspective.

## How page straightening works (`Dewarp.swift`, `OCREngine+Dewarp.swift`)

Printed lines are straight, parallel and evenly spaced on the paper, so the way they bend in the photo shows how the page is distorted. This works on any part of a page: it doesn't need the page's edges or margins.

1. **First pass.** Vision reads the photo as usual. For each line on the main page, the app takes the centre of every word (from `VNRecognizedText.boundingBox(for:)`) plus the line's two ends.
2. **Fit the page shape.** In a frame rotated to the main text direction, every line follows `y = v + D(x, v)`: `v` is the line's height on the flat page, and `D` is one smooth polynomial for the whole page (cubic along the lines, quadratic down the page). This is a small linear least-squares problem, solved in well under a millisecond. Outlying word boxes are dropped and the fit is repeated once. Only the main page is fitted, because the two pages of an open book bend in opposite directions.
3. **Decide.** If the lines bend by less than half a text height and their direction varies by less than about 3°, the page is left as it is and the first pass is used. Flat pages cost nothing extra.
4. **Straighten.** A lookup grid (one node every 16 px) maps each pixel of the flat page back to the photo, measuring along each bent line by arc length so that text squeezed by the curve is stretched back out. The photo is resampled into an 8-bit grey image with Accelerate (`vImage`) and a parallel bilinear remap. Only the main page's text, plus a margin of three text heights, is drawn. It is drawn from the photo at its original resolution (decoded at up to 4096 px, against 2560 px for the first pass) and at that larger size, so thin marks such as quotes, commas and question marks aren't softened by the resampling. Line positions still come back in the 2560 px photo's pixels.
5. **Second pass.** Vision reads the straightened image. Each new line's corners and outline are mapped back through the grid onto the photo, so line boxes, selection highlights and Reflow all keep working in photo coordinates. Lines from the other page come from the first pass.
6. **Safety net.** If the second pass reads less than 80% as much text as the first did on that page, the first pass is kept.

This is a 2D model of the lines, not a 3D model of the paper. It handles bending near the spine, a tilted camera and partial pages. It doesn't correct sideways slant of the letters (the left margin leaning in on a tilted photo), which Vision copes with well.

## Tests

The reflow, swipe-to-highlight and page-straightening logic have unit tests in `Tests/ReflowTests` and `Tests/DewarpTests`, run with `swift test` from the repository folder (or open `Package.swift` in Xcode and press ⌘U). `Tests/ReflowTests/Fixtures` holds recorded pages as JSON: each line's text, confidence, upright box and corners. `Tests/DewarpTests` checks the fit on synthetic curved, flat and partial pages with a known shape, the image resampling, and word-centre samples from the curved test photo.

## Notes

- This was written without access to a Mac, so it hasn't been compiled yet. If Xcode reports an error, it is most likely in `ContinuityCameraImport.swift`, which uses the least common APIs. You can delete that file, and the `.modifier(ContinuityCameraImport())` line in `ContentView.swift`, without affecting anything else.
- Photos are scaled to 2560 px on the long side before recognition, and Vision detects the language, with English and Spanish as hints (`OCREngine.swift`); add other languages you read in there. Each run prints its timing to the Xcode console, split into first pass, straightening and second pass, and shows it in the status line.
- It uses `VNRecognizeTextRequest` (the long-standing Vision API). Switching to the newer Swift-native `RecognizeTextRequest` only means changing `OCREngine.swift`.
- The app isn't sandboxed, which keeps file access simple for a test build. Turn on App Sandbox (with user-selected file access) before distributing it.
