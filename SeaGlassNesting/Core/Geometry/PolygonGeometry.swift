import Foundation

public enum GeometryError: Error, Equatable, LocalizedError, Sendable {
    case tooFewVertices
    case degeneratePolygon
    case nonFiniteCoordinate
    case selfIntersection
    case decompositionFailed

    public var errorDescription: String? {
        switch self {
        case .tooFewVertices: return "A polygon needs at least three distinct vertices."
        case .degeneratePolygon: return "The polygon has no usable area."
        case .nonFiniteCoordinate: return "Polygon coordinates must be finite."
        case .selfIntersection: return "The contour crosses itself."
        case .decompositionFailed: return "The polygon could not be decomposed into convex cells."
        }
    }
}

/// Robust-enough predicates for small, millimetre-scale contours.
///
/// This is not an arbitrary-precision computational-geometry package. Before
/// nesting, contours should be denoised and simplified so adjacent points are
/// not much closer than `defaultEpsilon` in the chosen unit.
public enum PolygonGeometry {
    public static let defaultEpsilon = 1e-8

    @inlinable
    public static func orientation(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
        (b - a).cross(c - a)
    }

    public static func validate(_ polygon: Polygon2D, epsilon: Double = defaultEpsilon) throws {
        let vertices = polygon.vertices
        guard vertices.count >= 3 else { throw GeometryError.tooFewVertices }
        guard vertices.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            throw GeometryError.nonFiniteCoordinate
        }
        guard polygon.area > epsilon * epsilon else { throw GeometryError.degeneratePolygon }

        let edges = polygon.edges
        for first in edges.indices {
            for second in edges.indices where second > first {
                let adjacent = second == first + 1 || (first == 0 && second == edges.count - 1)
                if adjacent { continue }
                if segmentsIntersect(edges[first], edges[second], includingEndpoints: true, epsilon: epsilon) {
                    throw GeometryError.selfIntersection
                }
            }
        }
    }

    /// Removes redundant adjacent and collinear samples without changing the ring.
    public static func cleaned(_ polygon: Polygon2D, epsilon: Double = defaultEpsilon) -> Polygon2D {
        var points = polygon.vertices
        guard points.count >= 3 else { return polygon }

        var changed = true
        while changed && points.count >= 3 {
            changed = false
            for index in points.indices {
                let previous = points[(index - 1 + points.count) % points.count]
                let current = points[index]
                let next = points[(index + 1) % points.count]
                if current.distance(to: previous) <= epsilon
                    || abs(orientation(previous, current, next)) <= epsilon
                        * Swift.max(1, (current - previous).length + (next - current).length) {
                    points.remove(at: index)
                    changed = true
                    break
                }
            }
        }
        return Polygon2D(vertices: points)
    }

    public static func pointOnSegment(
        _ point: Vec2,
        _ segment: Segment2D,
        epsilon: Double = defaultEpsilon
    ) -> Bool {
        let segmentLength = segment.vector.length
        let tolerance = epsilon * Swift.max(1, segmentLength)
        guard abs(orientation(segment.start, segment.end, point)) <= tolerance else { return false }
        return point.x >= Swift.min(segment.start.x, segment.end.x) - epsilon
            && point.x <= Swift.max(segment.start.x, segment.end.x) + epsilon
            && point.y >= Swift.min(segment.start.y, segment.end.y) - epsilon
            && point.y <= Swift.max(segment.start.y, segment.end.y) + epsilon
    }

    public static func segmentsIntersect(
        _ first: Segment2D,
        _ second: Segment2D,
        includingEndpoints: Bool = true,
        epsilon: Double = defaultEpsilon
    ) -> Bool {
        let o1 = orientation(first.start, first.end, second.start)
        let o2 = orientation(first.start, first.end, second.end)
        let o3 = orientation(second.start, second.end, first.start)
        let o4 = orientation(second.start, second.end, first.end)

        let proper = ((o1 > epsilon && o2 < -epsilon) || (o1 < -epsilon && o2 > epsilon))
            && ((o3 > epsilon && o4 < -epsilon) || (o3 < -epsilon && o4 > epsilon))
        if proper { return true }
        guard includingEndpoints else { return false }

        return (abs(o1) <= epsilon && pointOnSegment(second.start, first, epsilon: epsilon))
            || (abs(o2) <= epsilon && pointOnSegment(second.end, first, epsilon: epsilon))
            || (abs(o3) <= epsilon && pointOnSegment(first.start, second, epsilon: epsilon))
            || (abs(o4) <= epsilon && pointOnSegment(first.end, second, epsilon: epsilon))
    }

    public static func contains(
        _ point: Vec2,
        in polygon: Polygon2D,
        includingBoundary: Bool = true,
        epsilon: Double = defaultEpsilon
    ) -> Bool {
        guard polygon.vertices.count >= 3 else { return false }
        if polygon.edges.contains(where: { pointOnSegment(point, $0, epsilon: epsilon) }) {
            return includingBoundary
        }

        var inside = false
        for edge in polygon.edges {
            let a = edge.start
            let b = edge.end
            let crossesScanline = (a.y > point.y) != (b.y > point.y)
            if crossesScanline {
                let crossingX = a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if crossingX > point.x { inside.toggle() }
            }
        }
        return inside
    }

    /// Returns true only when polygon interiors overlap. Boundary contact is legal
    /// for zero-clearance nesting.
    public static func interiorsOverlap(
        _ first: Polygon2D,
        _ second: Polygon2D,
        epsilon: Double = defaultEpsilon
    ) -> Bool {
        for edgeA in first.edges {
            for edgeB in second.edges {
                if segmentsIntersect(edgeA, edgeB, includingEndpoints: false, epsilon: epsilon) {
                    return true
                }
            }
        }

        if first.vertices.contains(where: { contains($0, in: second, includingBoundary: false, epsilon: epsilon) }) {
            return true
        }
        if second.vertices.contains(where: { contains($0, in: first, includingBoundary: false, epsilon: epsilon) }) {
            return true
        }

        // Handles coincident polygons whose vertices all lie on the other boundary.
        return contains(first.centroid, in: second, includingBoundary: false, epsilon: epsilon)
            || contains(second.centroid, in: first, includingBoundary: false, epsilon: epsilon)
    }

    public static func distance(from point: Vec2, to segment: Segment2D) -> Double {
        let vector = segment.vector
        let denominator = vector.lengthSquared
        guard denominator > 1e-24 else { return point.distance(to: segment.start) }
        let parameter = Swift.max(0, Swift.min(1, (point - segment.start).dot(vector) / denominator))
        return point.distance(to: segment.start + vector * parameter)
    }

    /// Minimum Euclidean boundary distance. Overlap, containment and touching all
    /// return zero.
    public static func minimumDistance(
        between first: Polygon2D,
        and second: Polygon2D,
        epsilon: Double = defaultEpsilon
    ) -> Double {
        if first.edges.contains(where: { edgeA in
            second.edges.contains(where: { segmentsIntersect(edgeA, $0, epsilon: epsilon) })
        }) || contains(first.centroid, in: second, epsilon: epsilon)
            || contains(second.centroid, in: first, epsilon: epsilon) {
            return 0
        }

        var result = Double.infinity
        for point in first.vertices {
            for edge in second.edges { result = Swift.min(result, distance(from: point, to: edge)) }
        }
        for point in second.vertices {
            for edge in first.edges { result = Swift.min(result, distance(from: point, to: edge)) }
        }
        return result
    }

    public static func convexHull(of points: [Vec2], epsilon: Double = defaultEpsilon) -> Polygon2D {
        let sorted = points.sorted {
            $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x
        }.reduce(into: [Vec2]()) { unique, point in
            if unique.last?.almostEquals(point, epsilon: epsilon) != true { unique.append(point) }
        }
        guard sorted.count > 2 else { return Polygon2D(vertices: sorted) }

        var lower: [Vec2] = []
        for point in sorted {
            while lower.count >= 2
                    && orientation(lower[lower.count - 2], lower[lower.count - 1], point) <= epsilon {
                lower.removeLast()
            }
            lower.append(point)
        }

        var upper: [Vec2] = []
        for point in sorted.reversed() {
            while upper.count >= 2
                    && orientation(upper[upper.count - 2], upper[upper.count - 1], point) <= epsilon {
                upper.removeLast()
            }
            upper.append(point)
        }
        lower.removeLast()
        upper.removeLast()
        return Polygon2D(vertices: lower + upper)
    }

    /// Mitered outward offset for a convex polygon. It is used to create
    /// clearance-aware NFP candidate points, not as a general concave buffer.
    public static func offsetConvex(
        _ polygon: Polygon2D,
        by distance: Double,
        epsilon: Double = defaultEpsilon
    ) -> Polygon2D? {
        guard polygon.vertices.count >= 3, distance >= 0 else { return nil }
        if distance <= epsilon { return polygon.counterClockwise() }
        let vertices = polygon.counterClockwise().vertices
        var result: [Vec2] = []

        for index in vertices.indices {
            let previous = vertices[(index - 1 + vertices.count) % vertices.count]
            let current = vertices[index]
            let next = vertices[(index + 1) % vertices.count]
            let previousDirection = (current - previous).normalized()
            let nextDirection = (next - current).normalized()
            let previousNormal = Vec2(x: previousDirection.y, y: -previousDirection.x)
            let nextNormal = Vec2(x: nextDirection.y, y: -nextDirection.x)
            let lineA = previous + previousNormal * distance
            let lineB = current + nextNormal * distance

            if let intersection = lineIntersection(
                originA: lineA,
                directionA: previousDirection,
                originB: lineB,
                directionB: nextDirection,
                epsilon: epsilon
            ) {
                result.append(intersection)
            } else {
                result.append(current + (previousNormal + nextNormal).normalized() * distance)
            }
        }
        return Polygon2D(vertices: result)
    }

    public static func lineIntersection(
        originA: Vec2,
        directionA: Vec2,
        originB: Vec2,
        directionB: Vec2,
        epsilon: Double = defaultEpsilon
    ) -> Vec2? {
        let denominator = directionA.cross(directionB)
        guard abs(denominator) > epsilon else { return nil }
        let parameter = (originB - originA).cross(directionB) / denominator
        return originA + directionA * parameter
    }
}
