import Foundation

public enum MinkowskiSum {
    /// Exact convex Minkowski sum obtained from the hull of pairwise vertex sums.
    /// Inputs must be convex; callers handling concave polygons should decompose
    /// them first and retain the resulting union of convex cells.
    public static func convex(_ first: Polygon2D, _ second: Polygon2D) throws -> Polygon2D {
        guard ConvexDecomposition.isConvex(first), ConvexDecomposition.isConvex(second) else {
            throw GeometryError.decompositionFailed
        }
        let sums = first.vertices.flatMap { a in second.vertices.map { b in a + b } }
        let hull = PolygonGeometry.convexHull(of: sums).counterClockwise()
        try hull.validated()
        return hull
    }
}

/// Configuration-space obstacle for a moving polygon relative to a fixed one.
/// `cells` represent the union A + (-B). A relative translation strictly inside
/// any cell means the two polygon interiors overlap. Keeping cells separate
/// avoids a complex Boolean-union implementation while preserving the predicate.
public struct NoFitPolygon: Sendable {
    public let cells: [Polygon2D]

    public init(cells: [Polygon2D]) {
        self.cells = cells
    }

    public static func build(fixed: Polygon2D, moving: Polygon2D) throws -> NoFitPolygon {
        let fixedCells = try ConvexDecomposition.decompose(fixed)
        let movingCells = try ConvexDecomposition.decompose(moving)
        let reflectedMoving = movingCells.map {
            Polygon2D(vertices: $0.vertices.map { -$0 }).counterClockwise()
        }

        var result: [Polygon2D] = []
        result.reserveCapacity(fixedCells.count * reflectedMoving.count)
        for fixedCell in fixedCells {
            for movingCell in reflectedMoving {
                result.append(try MinkowskiSum.convex(fixedCell, movingCell))
            }
        }
        return NoFitPolygon(cells: result)
    }

    public func contains(
        relativeTranslation: Vec2,
        includingBoundary: Bool = false
    ) -> Bool {
        cells.contains {
            PolygonGeometry.contains(
                relativeTranslation,
                in: $0,
                includingBoundary: includingBoundary
            )
        }
    }

    /// Vertices of clearance-expanded convex cells are useful contact candidates
    /// for bottom-left style placement. The final layout is independently checked
    /// using polygon intersection and minimum boundary distance.
    public func candidateVertices(clearance: Double) -> [Vec2] {
        cells.flatMap { cell in
            guard clearance > 0 else { return cell.vertices }
            return PolygonGeometry.offsetConvex(cell, by: clearance)?.vertices ?? cell.vertices
        }
    }
}

