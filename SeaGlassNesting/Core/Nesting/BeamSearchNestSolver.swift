import Foundation

/// Deterministic multi-order beam search.
///
/// Collision predicates use NFPs built from Minkowski sums. Search is bounded by
/// discrete rotations and a candidate budget, so the result is deliberately
/// described as the best recommendation among explored candidates rather than a
/// proof of the continuous global optimum.
public struct BeamSearchNestSolver: Sendable {
    public init() {}

    public func solve(
        pieces inputPieces: [NestingPiece],
        container: RectangularContainer,
        options: NestingOptions,
        onProgress: @escaping @MainActor (SolverProgress) async -> Void = { _ in }
    ) async throws -> SolverResult {
        let pieces = try inputPieces.map { piece -> NestingPiece in
            let cleaned = PolygonGeometry.cleaned(piece.polygon).counterClockwise().normalizedToBoundsOrigin()
            try cleaned.validated()
            return NestingPiece(id: piece.id, polygon: cleaned)
        }
        guard !pieces.isEmpty else {
            return SolverResult(placements: [], evaluatedCandidates: 0, allPiecesPlaced: true)
        }

        let orders = searchOrders(for: pieces)
        let reportStride = max(1, options.candidateBudget / 24)
        var evaluated = 0
        var best = SearchState.empty

        orderLoop: for order in orders {
            var states = [SearchState.empty]
            pieceLoop: for pieceIndex in order {
                try Task.checkCancellation()
                var expanded: [SearchState] = []
                let variants = variants(for: pieces[pieceIndex], stepDegrees: options.rotationStepDegrees)

                stateLoop: for state in states {
                    for variant in variants {
                        let origins = try candidateOrigins(
                            for: variant,
                            state: state,
                            container: container,
                            clearance: options.clearance
                        )
                        for origin in origins {
                            try Task.checkCancellation()
                            evaluated += 1
                            if try isFeasible(
                                variant: variant,
                                origin: origin,
                                against: state,
                                container: container,
                                clearance: options.clearance
                            ) {
                                let placement = SolverPlacement(
                                    pieceID: pieces[pieceIndex].id,
                                    origin: origin,
                                    rotationDegrees: variant.rotationDegrees,
                                    polygon: variant.polygon
                                )
                                let next = state.adding(placement)
                                expanded.append(next)
                                if next.isBetter(than: best, container: container) { best = next }
                            }

                            if evaluated.isMultiple(of: reportStride) {
                                await onProgress(
                                    SolverProgress(
                                        evaluatedCandidates: min(evaluated, options.candidateBudget),
                                        candidateBudget: options.candidateBudget,
                                        bestPlacements: best.placements
                                    )
                                )
                                await Task.yield()
                            }
                            if evaluated >= options.candidateBudget { break stateLoop }
                        }
                    }
                }

                if evaluated >= options.candidateBudget { break orderLoop }

                // A state advances only after the current piece is placed. This
                // deliberately forbids the search from skipping a selected piece
                // merely to fit a later, smaller one.
                guard !expanded.isEmpty else {
                    break pieceLoop
                }
                states = Array(
                    expanded
                        .sorted { $0.isBetter(than: $1, container: container) }
                        .prefix(options.beamWidth)
                )
                if let localBest = states.first,
                   localBest.isBetter(than: best, container: container) {
                    best = localBest
                }
            }
        }

        await onProgress(
            SolverProgress(
                evaluatedCandidates: min(evaluated, options.candidateBudget),
                candidateBudget: options.candidateBudget,
                bestPlacements: best.placements
            )
        )

        let verified = try best.placements.allSatisfy { placement in
            try isFeasible(
                variant: Variant(polygon: placement.polygon, rotationDegrees: placement.rotationDegrees),
                origin: placement.origin,
                against: SearchState(
                    placements: best.placements.filter { $0.pieceID != placement.pieceID },
                    placedArea: best.placedArea - placement.polygon.area
                ),
                container: container,
                clearance: options.clearance
            )
        }
        guard verified else { throw GeometryError.decompositionFailed }

        return SolverResult(
            placements: best.placements,
            evaluatedCandidates: min(evaluated, options.candidateBudget),
            allPiecesPlaced: best.placements.count == pieces.count
        )
    }

    private func searchOrders(for pieces: [NestingPiece]) -> [[Int]] {
        let indices = Array(pieces.indices)
        let byArea = indices.sorted {
            if pieces[$0].polygon.area == pieces[$1].polygon.area { return $0 < $1 }
            return pieces[$0].polygon.area > pieces[$1].polygon.area
        }
        let byLongestSide = indices.sorted {
            let first = max(pieces[$0].polygon.bounds.width, pieces[$0].polygon.bounds.height)
            let second = max(pieces[$1].polygon.bounds.width, pieces[$1].polygon.bounds.height)
            return first == second ? $0 < $1 : first > second
        }
        var seen = Set<String>()
        return [byArea, byLongestSide, indices].filter { order in
            let key = order.map { String($0) }.joined(separator: ",")
            return seen.insert(key).inserted
        }
    }

    private func variants(for piece: NestingPiece, stepDegrees: Int) -> [Variant] {
        let angles = stride(from: 0, to: 360, by: max(1, stepDegrees))
        var unique: [Variant] = []

        for degrees in angles {
            let radians = Double(degrees) * .pi / 180
            let rotated = piece.polygon
                .rotated(by: radians, around: piece.polygon.centroid)
                .normalizedToBoundsOrigin()

            // Symmetric pieces can produce identical polygons at several angles.
            // Keeping every duplicate crowds useful positions out of a small beam.
            guard !unique.contains(where: {
                polygonsAreEquivalent($0.polygon, rotated)
            }) else { continue }

            unique.append(
                Variant(polygon: rotated, rotationDegrees: Double(degrees))
            )
        }

        return unique
    }

    private func polygonsAreEquivalent(
        _ first: Polygon2D,
        _ second: Polygon2D,
        epsilon: Double = 1e-7
    ) -> Bool {
        guard first.vertices.count == second.vertices.count else { return false }
        return first.vertices.allSatisfy { firstVertex in
            second.vertices.contains {
                firstVertex.almostEquals($0, epsilon: epsilon)
            }
        }
    }

    private func candidateOrigins(
        for variant: Variant,
        state: SearchState,
        container: RectangularContainer,
        clearance: Double
    ) throws -> [Vec2] {
        let bounds = variant.polygon.bounds
        let minX = container.edgeMargin - bounds.min.x
        let minY = container.edgeMargin - bounds.min.y
        let maxX = container.width - container.edgeMargin - bounds.max.x
        let maxY = container.height - container.edgeMargin - bounds.max.y
        guard minX <= maxX, minY <= maxY else { return [] }

        var values = [
            Vec2(x: minX, y: minY),
            Vec2(x: maxX, y: minY),
            Vec2(x: minX, y: maxY),
            Vec2(x: maxX, y: maxY),
            Vec2(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        ]

        for placed in state.placements {
            let nfp = try NoFitPolygon.build(fixed: placed.polygon, moving: variant.polygon)
            for contact in nfp.candidateVertices(clearance: clearance) {
                values.append(placed.origin + contact)
                values.append(placed.origin + Vec2(x: contact.x, y: 0))
                values.append(placed.origin + Vec2(x: 0, y: contact.y))
            }
        }

        let spacing = max(4.0, min(bounds.width, bounds.height) * 0.45)
        var y = minY
        while y <= maxY + 1e-7 {
            var x = minX
            while x <= maxX + 1e-7 {
                values.append(Vec2(x: min(x, maxX), y: min(y, maxY)))
                x += spacing
            }
            y += spacing
        }

        var seen = Set<QuantizedPoint>()
        return Array(values
            .filter { $0.x >= minX - 1e-7 && $0.x <= maxX + 1e-7 && $0.y >= minY - 1e-7 && $0.y <= maxY + 1e-7 }
            .filter { seen.insert(QuantizedPoint($0)).inserted }
            .sorted {
                let first = $0.y * container.width + $0.x
                let second = $1.y * container.width + $1.x
                if first != second { return first < second }
                if $0.x != $1.x { return $0.x < $1.x }
                return $0.y < $1.y
            }
            .prefix(6))
    }

    private func isFeasible(
        variant: Variant,
        origin: Vec2,
        against state: SearchState,
        container: RectangularContainer,
        clearance: Double
    ) throws -> Bool {
        let world = variant.polygon.translated(by: origin)
        let usable = BoundingBox2D(
            min: Vec2(x: container.edgeMargin, y: container.edgeMargin),
            max: Vec2(
                x: container.width - container.edgeMargin,
                y: container.height - container.edgeMargin
            )
        )
        guard world.vertices.allSatisfy({ usable.contains($0, margin: -1e-7) }) else { return false }

        for placed in state.placements {
            let relative = origin - placed.origin
            let nfp = try NoFitPolygon.build(fixed: placed.polygon, moving: variant.polygon)
            if nfp.contains(relativeTranslation: relative, includingBoundary: false) { return false }

            let fixedWorld = placed.worldPolygon
            if PolygonGeometry.interiorsOverlap(fixedWorld, world) { return false }
            if clearance > 0,
               PolygonGeometry.minimumDistance(between: fixedWorld, and: world) < clearance - 1e-7 {
                return false
            }
        }
        return true
    }
}

private struct Variant: Sendable {
    let polygon: Polygon2D
    let rotationDegrees: Double
}

private struct SearchState: Sendable {
    var placements: [SolverPlacement]
    var placedArea: Double

    static let empty = SearchState(placements: [], placedArea: 0)

    func adding(_ placement: SolverPlacement) -> SearchState {
        SearchState(
            placements: placements + [placement],
            placedArea: placedArea + placement.polygon.area
        )
    }

    func isBetter(than other: SearchState, container: RectangularContainer) -> Bool {
        if placements.count != other.placements.count { return placements.count > other.placements.count }
        if abs(placedArea - other.placedArea) > 1e-7 { return placedArea > other.placedArea }

        let firstBounds = occupiedBounds
        let secondBounds = other.occupiedBounds
        if abs(firstBounds.area - secondBounds.area) > 1e-7 { return firstBounds.area < secondBounds.area }
        let target = Vec2(x: container.width / 2, y: container.height / 2)
        let firstDistance = firstBounds.center.distanceSquared(to: target)
        let secondDistance = secondBounds.center.distanceSquared(to: target)
        if abs(firstDistance - secondDistance) > 1e-7 { return firstDistance < secondDistance }

        let firstKey = placements.map { "\($0.pieceID.uuidString):\($0.origin.x):\($0.origin.y):\($0.rotationDegrees)" }.joined()
        let secondKey = other.placements.map { "\($0.pieceID.uuidString):\($0.origin.x):\($0.origin.y):\($0.rotationDegrees)" }.joined()
        return firstKey < secondKey
    }

    private var occupiedBounds: BoundingBox2D {
        guard let first = placements.first?.worldPolygon.bounds else {
            return BoundingBox2D(min: .zero, max: .zero)
        }
        return placements.dropFirst().reduce(first) { $0.union($1.worldPolygon.bounds) }
    }
}

private struct QuantizedPoint: Hashable {
    let x: Int
    let y: Int

    init(_ point: Vec2) {
        x = Int((point.x * 100).rounded())
        y = Int((point.y * 100).rounded())
    }
}
