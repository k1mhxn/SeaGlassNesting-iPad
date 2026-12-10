import SwiftUI

struct SeaGlassOutlineShape: Shape {
    let points: [NormalizedPoint]

    func path(in rect: CGRect) -> Path {
        guard let first = points.first else {
            return Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.28)
        }

        var path = Path()
        path.move(
            to: CGPoint(
                x: rect.minX + CGFloat(first.x) * rect.width,
                y: rect.minY + CGFloat(first.y) * rect.height
            )
        )
        for point in points.dropFirst() {
            path.addLine(
                to: CGPoint(
                    x: rect.minX + CGFloat(point.x) * rect.width,
                    y: rect.minY + CGFloat(point.y) * rect.height
                )
            )
        }
        path.closeSubpath()
        return path
    }
}

struct SeaGlassPieceView: View {
    let piece: RecognizedSeaGlass
    var label: String?
    var outlineOverride: [NormalizedPoint]? = nil

    var body: some View {
        let points = outlineOverride ?? piece.outline

        SeaGlassOutlineShape(points: points)
            .fill(
                LinearGradient(
                    colors: [piece.color.swiftUIColor.opacity(0.58), piece.color.swiftUIColor.opacity(0.90)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                SeaGlassOutlineShape(points: points)
                    .stroke(.white.opacity(0.80), lineWidth: 2)
            }
            .overlay {
                if let label {
                    Text(label)
                        .font(.caption2.weight(.black))
                        .foregroundStyle(SeaGlassTheme.ink)
                        .padding(5)
                        .background(.white.opacity(0.82), in: Circle())
                }
            }
            .shadow(color: piece.color.swiftUIColor.opacity(0.26), radius: 5, y: 3)
            .accessibilityLabel(piece.label)
    }
}

struct NestingBoardView: View {
    let pieces: [RecognizedSeaGlass]
    let placements: [PiecePlacement]
    let frameSize: MillimeterSize
    let edgeMargin: Double
    var showsSequenceNumbers = false
    var showsGrid = true

    var body: some View {
        GeometryReader { proxy in
            let horizontalPadding: CGFloat = 28
            let verticalPadding: CGFloat = 28
            let usableWidth = max(1, proxy.size.width - horizontalPadding * 2)
            let usableHeight = max(1, proxy.size.height - verticalPadding * 2)
            let frameWidth = CGFloat(frameSize.width)
            let frameHeight = CGFloat(frameSize.height)
            let margin = CGFloat(edgeMargin)
            let scale = min(usableWidth / frameWidth, usableHeight / frameHeight)
            let boardWidth = frameWidth * scale
            let boardHeight = frameHeight * scale
            let originX = (proxy.size.width - boardWidth) / 2
            let originY = (proxy.size.height - boardHeight) / 2

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.72))
                    .overlay {
                        if showsGrid {
                            BoardGrid()
                                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(SeaGlassTheme.oceanDark.opacity(0.72), lineWidth: 3)
                    }
                    .frame(width: boardWidth, height: boardHeight)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)

                RoundedRectangle(cornerRadius: max(4, 24 - margin * scale / 2), style: .continuous)
                    .stroke(SeaGlassTheme.warning.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                    .frame(
                        width: max(1, boardWidth - margin * scale * 2),
                        height: max(1, boardHeight - margin * scale * 2)
                    )
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)

                ForEach(Array(pieces.enumerated()), id: \.element.id) { index, piece in
                    if let placement = placements.first(where: { $0.pieceID == piece.id }) {
                        let layoutSize = placement.layoutSize ?? piece.size
                        let displayRotation = placement.layoutOutline == nil ? placement.rotationDegrees : 0
                        SeaGlassPieceView(
                            piece: piece,
                            label: showsSequenceNumbers ? "\(index + 1)" : nil,
                            outlineOverride: placement.layoutOutline
                        )
                            .frame(width: CGFloat(layoutSize.width) * scale, height: CGFloat(layoutSize.height) * scale)
                            .rotationEffect(.degrees(displayRotation))
                            .position(
                                x: originX + CGFloat(placement.originX + layoutSize.width / 2) * scale,
                                y: originY + CGFloat(placement.originY + layoutSize.height / 2) * scale
                            )
                    }
                }
            }
            .clipped()
        }
        .background(SeaGlassTheme.sand.opacity(0.54), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Text("\(Int(frameSize.width)) × \(Int(frameSize.height)) mm")
                .font(.caption.weight(.bold))
                .foregroundStyle(SeaGlassTheme.mutedInk)
                .padding(10)
                .background(.white.opacity(0.82), in: Capsule())
                .padding(14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("티코스터 틀 안의 바다유리 배치")
    }
}

private struct BoardGrid: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 24
            var path = Path()
            var x: CGFloat = spacing
            while x < size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y: CGFloat = spacing
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(SeaGlassTheme.line.opacity(0.34)), lineWidth: 1)
        }
    }
}
