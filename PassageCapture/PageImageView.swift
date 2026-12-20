import SwiftUI

/// The photo with Vision's line outlines drawn on top (tilted with the text when Vision gives corners).
///  • blue outline — lines on the page being reflowed
///  • grey dashed outline — lines on the other page (click one to switch pages)
///  • orange outline — low confidence
///  • yellow fill — lines covered by your current text selection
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

                    if showBoxes {
                        ForEach(state.lines) { line in
                            // Each line's own tilted outline when Vision gave one, otherwise its upright box.
                            // The view keeps the line's upright frame (as before, so clicks and tooltips stay
                            // local to the line) and draws the outline inside it.
                            let r = line.rect
                            let frame = CGRect(x: r.minX * scale, y: r.minY * scale,
                                               width: r.width * scale, height: r.height * scale)
                            let outline = LineOutline(points: corners(of: line).map {
                                CGPoint(x: $0.x * scale - frame.minX, y: $0.y * scale - frame.minY)
                            })
                            box(outline,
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
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
    }

    private func corners(of line: OCRLine) -> [CGPoint] {
        if let q = line.quad { return [q.topLeft, q.topRight, q.bottomRight, q.bottomLeft] }
        let r = line.rect
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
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

/// A closed outline through the given points, relative to the top-left of the view it is drawn in.
private struct LineOutline: Shape {
    var points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }
}
