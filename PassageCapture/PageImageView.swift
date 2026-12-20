import SwiftUI

/// The photo with Vision's line boxes drawn on top.
///  • blue outline — lines on the page being reflowed
///  • grey dashed outline — lines on the other page (click one to switch pages)
///  • orange outline — low confidence
///  • yellow fill — lines covered by your current text selection
/// Drag across the lines to select a passage, like a highlighter.
struct PageImageView: View {
    @Environment(AppState.self) private var state
    var showBoxes: Bool

    var body: some View {
        GeometryReader { geo in
            if let cg = state.image {
                let imageSize = CGSize(width: cg.width, height: cg.height)
                let scale = min(geo.size.width / imageSize.width, geo.size.height / imageSize.height)
                let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
                let inColumn = state.columnLineIDs
                let lowConfidence = state.lowConfidenceLineIDs

                ZStack(alignment: .topLeading) {
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .frame(width: drawn.width, height: drawn.height)

                    if state.showFlattened, let flat = state.flattenedImage {
                        // The page as Vision read it on the second pass. Line boxes belong to the photo,
                        // so they're hidden here.
                        Image(decorative: flat, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(width: drawn.width, height: drawn.height)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if showBoxes {
                        ForEach(state.lines) { line in
                            let r = line.rect
                            let frame = CGRect(x: r.minX * scale, y: r.minY * scale,
                                               width: r.width * scale, height: r.height * scale)
                            box(LineOutline(line: line, scale: scale),
                                selected: state.selectedLineIDs.contains(line.id),
                                inColumn: inColumn.contains(line.id),
                                lowConfidence: lowConfidence.contains(line.id))
                                .frame(width: max(frame.width, 2), height: max(frame.height, 2))
                                .position(x: frame.midX, y: frame.midY)
                                .onTapGesture { state.selectColumn(containing: line.id) }
                                .help(line.text)
                        }
                    }
                }
                .frame(width: drawn.width, height: drawn.height)
                // Swipe to highlight: drag across the printed lines, like a highlighter pen. Only on the
                // photo, where the line positions belong (not on the straightened page).
                .simultaneousGesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { drag in
                            state.swipeChanged(from: CGPoint(x: drag.startLocation.x / scale, y: drag.startLocation.y / scale),
                                               to: CGPoint(x: drag.location.x / scale, y: drag.location.y / scale))
                        }
                        .onEnded { _ in state.swipeEnded() },
                    including: state.showFlattened && state.flattenedImage != nil ? .subviews : .all)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
    }

    @ViewBuilder
    private func box(_ shape: LineOutline, selected: Bool, inColumn: Bool, lowConfidence: Bool) -> some View {
        let stroke: Color = !inColumn ? .gray.opacity(0.6) : (lowConfidence ? .orange : .blue.opacity(0.7))
        shape
            .fill(selected ? Color.yellow.opacity(0.4) : Color.clear)
            .overlay(shape.stroke(stroke, style: StrokeStyle(lineWidth: 1, dash: inColumn ? [] : [3, 3])))
            .contentShape(shape)
    }
}

/// A line's outline on the photo: its tilted corners when known, otherwise its upright box.
/// Drawing the tilted outline keeps neighbouring lines on a skewed page from overlapping.
/// Drawn in a frame the size of the line's upright box, so the path is relative to that box.
struct LineOutline: Shape {
    var line: OCRLine
    var scale: CGFloat

    func path(in _: CGRect) -> Path {
        var path = Path()
        let r = line.rect
        if let q = line.quad {
            path.addLines([q.topLeft, q.topRight, q.bottomRight, q.bottomLeft].map {
                CGPoint(x: ($0.x - r.minX) * scale, y: ($0.y - r.minY) * scale)
            })
            path.closeSubpath()
        } else {
            path.addRoundedRect(in: CGRect(x: 0, y: 0, width: max(r.width * scale, 2), height: max(r.height * scale, 2)),
                                cornerSize: CGSize(width: 2, height: 2))
        }
        return path
    }
}
