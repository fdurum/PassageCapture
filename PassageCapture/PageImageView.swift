import SwiftUI

/// The photo with Vision's line boxes drawn on top.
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
                            let r = line.rect
                            let frame = CGRect(x: r.minX * scale, y: r.minY * scale,
                                               width: r.width * scale, height: r.height * scale)
                            box(selected: state.selectedLineIDs.contains(line.id),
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

    @ViewBuilder
    private func box(selected: Bool, inColumn: Bool, lowConfidence: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        let stroke: Color = !inColumn ? .gray.opacity(0.6) : (lowConfidence ? .orange : .blue.opacity(0.7))
        shape
            .fill(selected ? Color.yellow.opacity(0.4) : Color.clear)
            .overlay(shape.stroke(stroke, style: StrokeStyle(lineWidth: 1, dash: inColumn ? [] : [3, 3])))
            .contentShape(shape)
    }
}
