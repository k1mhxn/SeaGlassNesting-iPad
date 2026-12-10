import Foundation

public struct Segment2D: Hashable, Codable, Sendable {
    public var start: Vec2
    public var end: Vec2

    public init(start: Vec2, end: Vec2) {
        self.start = start
        self.end = end
    }

    public var vector: Vec2 { end - start }
    public var length: Double { start.distance(to: end) }
}

/// A simple polygon represented by an open vertex ring (the first point is not
/// repeated at the end). Algorithms accept clockwise or counter-clockwise input.
///
/// The initializer removes only adjacent duplicate points. Call `validated()`
/// before using untrusted contours from Vision/ARKit; self-intersecting rings are
/// intentionally rejected by decomposition and nesting algorithms.
public struct Polygon2D: Equatable, Codable, Sendable {
    public private(set) var vertices: [Vec2]

    public init(vertices: [Vec2]) {
        var result: [Vec2] = []
        result.reserveCapacity(vertices.count)
        for vertex in vertices where result.last?.almostEquals(vertex, epsilon: 1e-10) != true {
            result.append(vertex)
        }
        if result.count > 1, result[0].almostEquals(result[result.count - 1], epsilon: 1e-10) {
            result.removeLast()
        }
        self.vertices = result
    }

    public var edges: [Segment2D] {
        guard vertices.count >= 2 else { return [] }
        return vertices.indices.map { index in
            Segment2D(start: vertices[index], end: vertices[(index + 1) % vertices.count])
        }
    }

    public var signedArea: Double {
        guard vertices.count >= 3 else { return 0 }
        var twiceArea = 0.0
        for edge in edges {
            twiceArea += edge.start.cross(edge.end)
        }
        return twiceArea / 2
    }

    public var area: Double { abs(signedArea) }
    public var isClockwise: Bool { signedArea < 0 }
    public var bounds: BoundingBox2D { BoundingBox2D(points: vertices) }
    public var perimeter: Double { edges.reduce(0) { $0 + $1.length } }

    /// Area-weighted centroid. Degenerate rings fall back to the vertex average.
    public var centroid: Vec2 {
        guard vertices.count >= 3 else {
            return vertices.isEmpty ? .zero : vertices.reduce(.zero, +) / Double(vertices.count)
        }

        var weighted = Vec2.zero
        var crossSum = 0.0
        for edge in edges {
            let cross = edge.start.cross(edge.end)
            weighted = weighted + (edge.start + edge.end) * cross
            crossSum += cross
        }
        guard abs(crossSum) > 1e-12 else {
            return vertices.reduce(.zero, +) / Double(vertices.count)
        }
        return weighted / (3 * crossSum)
    }

    public func reversed() -> Polygon2D {
        Polygon2D(vertices: Array(vertices.reversed()))
    }

    public func counterClockwise() -> Polygon2D {
        isClockwise ? reversed() : self
    }

    public func translated(by offset: Vec2) -> Polygon2D {
        Polygon2D(vertices: vertices.map { $0 + offset })
    }

    public func rotated(by radians: Double, around origin: Vec2 = .zero) -> Polygon2D {
        Polygon2D(vertices: vertices.map { ($0 - origin).rotated(by: radians) + origin })
    }

    public func transformed(rotationRadians: Double, translation: Vec2) -> Polygon2D {
        rotated(by: rotationRadians).translated(by: translation)
    }

    /// Moves the lower-left corner of the axis-aligned bounds to `(0, 0)`.
    public func normalizedToBoundsOrigin() -> Polygon2D {
        translated(by: -bounds.min)
    }

    @discardableResult
    public func validated(epsilon: Double = PolygonGeometry.defaultEpsilon) throws -> Polygon2D {
        try PolygonGeometry.validate(self, epsilon: epsilon)
        return self
    }

    public func contains(_ point: Vec2, includingBoundary: Bool = true) -> Bool {
        PolygonGeometry.contains(point, in: self, includingBoundary: includingBoundary)
    }
}
