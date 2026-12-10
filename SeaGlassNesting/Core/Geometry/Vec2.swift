import Foundation

/// A small, dependency-free two-dimensional vector used by the nesting core.
///
/// Coordinates are expressed in the caller's unit (normally millimetres). The
/// geometry engine deliberately uses `Double`; convert to `CGPoint` only at the
/// UI boundary so measured dimensions do not lose precision.
public struct Vec2: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    @inlinable
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Vec2(x: 0, y: 0)

    @inlinable public static prefix func - (value: Vec2) -> Vec2 {
        Vec2(x: -value.x, y: -value.y)
    }

    @inlinable public static func + (lhs: Vec2, rhs: Vec2) -> Vec2 {
        Vec2(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    @inlinable public static func - (lhs: Vec2, rhs: Vec2) -> Vec2 {
        Vec2(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    @inlinable public static func * (lhs: Vec2, rhs: Double) -> Vec2 {
        Vec2(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    @inlinable public static func * (lhs: Double, rhs: Vec2) -> Vec2 {
        rhs * lhs
    }

    @inlinable public static func / (lhs: Vec2, rhs: Double) -> Vec2 {
        Vec2(x: lhs.x / rhs, y: lhs.y / rhs)
    }

    @inlinable public func dot(_ other: Vec2) -> Double {
        x * other.x + y * other.y
    }

    /// The scalar z component of the 3-D cross product.
    @inlinable public func cross(_ other: Vec2) -> Double {
        x * other.y - y * other.x
    }

    @inlinable public var lengthSquared: Double { dot(self) }
    @inlinable public var length: Double { sqrt(lengthSquared) }

    @inlinable public func distanceSquared(to other: Vec2) -> Double {
        (self - other).lengthSquared
    }

    @inlinable public func distance(to other: Vec2) -> Double {
        sqrt(distanceSquared(to: other))
    }

    @inlinable public func normalized(epsilon: Double = 1e-12) -> Vec2 {
        let magnitude = length
        return magnitude <= epsilon ? .zero : self / magnitude
    }

    @inlinable public func rotated(by radians: Double) -> Vec2 {
        let cosine = cos(radians)
        let sine = sin(radians)
        return Vec2(x: cosine * x - sine * y, y: sine * x + cosine * y)
    }

    @inlinable public func almostEquals(_ other: Vec2, epsilon: Double = 1e-9) -> Bool {
        distanceSquared(to: other) <= epsilon * epsilon
    }
}

/// An axis-aligned bounding box. Empty input produces a zero-sized box at the
/// origin rather than infinities, which keeps UI previews safe.
public struct BoundingBox2D: Hashable, Codable, Sendable {
    public var min: Vec2
    public var max: Vec2

    public init(min: Vec2, max: Vec2) {
        self.min = min
        self.max = max
    }

    public init(points: [Vec2]) {
        guard let first = points.first else {
            self.init(min: .zero, max: .zero)
            return
        }

        var minimum = first
        var maximum = first
        for point in points.dropFirst() {
            minimum.x = Swift.min(minimum.x, point.x)
            minimum.y = Swift.min(minimum.y, point.y)
            maximum.x = Swift.max(maximum.x, point.x)
            maximum.y = Swift.max(maximum.y, point.y)
        }
        self.init(min: minimum, max: maximum)
    }

    public var width: Double { max.x - min.x }
    public var height: Double { max.y - min.y }
    public var area: Double { Swift.max(0, width) * Swift.max(0, height) }
    public var center: Vec2 { (min + max) / 2 }

    public func contains(_ point: Vec2, margin: Double = 0) -> Bool {
        point.x >= min.x + margin && point.x <= max.x - margin
            && point.y >= min.y + margin && point.y <= max.y - margin
    }

    public func union(_ other: BoundingBox2D) -> BoundingBox2D {
        BoundingBox2D(
            min: Vec2(x: Swift.min(min.x, other.min.x), y: Swift.min(min.y, other.min.y)),
            max: Vec2(x: Swift.max(max.x, other.max.x), y: Swift.max(max.y, other.max.y))
        )
    }
}
