import Foundation

/// Ear-clipping decomposition for a validated simple polygon.
///
/// Vision contours can be concave. NFP construction decomposes them into
/// convex cells first, which lets every cell pair use an exact convex
/// Minkowski sum without a fragile polygon-union dependency.
public enum ConvexDecomposition {
    public static func decompose(
        _ input: Polygon2D,
        epsilon: Double = PolygonGeometry.defaultEpsilon
    ) throws -> [Polygon2D] {
        let polygon = PolygonGeometry.cleaned(input, epsilon: epsilon).counterClockwise()
        try polygon.validated(epsilon: epsilon)

        if isConvex(polygon, epsilon: epsilon) {
            return [polygon]
        }

        var indices = Array(polygon.vertices.indices)
        var triangles: [Polygon2D] = []
        var guardCounter = 0

        while indices.count > 3 {
            guardCounter += 1
            guard guardCounter <= polygon.vertices.count * polygon.vertices.count else {
                throw GeometryError.decompositionFailed
            }

            var clipped = false
            for cursor in indices.indices {
                let previousIndex = indices[(cursor - 1 + indices.count) % indices.count]
                let currentIndex = indices[cursor]
                let nextIndex = indices[(cursor + 1) % indices.count]
                let previous = polygon.vertices[previousIndex]
                let current = polygon.vertices[currentIndex]
                let next = polygon.vertices[nextIndex]

                guard PolygonGeometry.orientation(previous, current, next) > epsilon else {
                    continue
                }

                let triangle = Polygon2D(vertices: [previous, current, next])
                let containsAnotherVertex = indices.contains { candidateIndex in
                    guard candidateIndex != previousIndex,
                          candidateIndex != currentIndex,
                          candidateIndex != nextIndex else { return false }
                    return PolygonGeometry.contains(
                        polygon.vertices[candidateIndex],
                        in: triangle,
                        includingBoundary: true,
                        epsilon: epsilon
                    )
                }

                guard !containsAnotherVertex else { continue }
                triangles.append(triangle)
                indices.remove(at: cursor)
                clipped = true
                break
            }

            guard clipped else { throw GeometryError.decompositionFailed }
        }

        triangles.append(Polygon2D(vertices: indices.map { polygon.vertices[$0] }))
        return triangles
    }

    public static func isConvex(
        _ polygon: Polygon2D,
        epsilon: Double = PolygonGeometry.defaultEpsilon
    ) -> Bool {
        let vertices = polygon.counterClockwise().vertices
        guard vertices.count >= 3 else { return false }
        for index in vertices.indices {
            let a = vertices[index]
            let b = vertices[(index + 1) % vertices.count]
            let c = vertices[(index + 2) % vertices.count]
            if PolygonGeometry.orientation(a, b, c) < -epsilon { return false }
        }
        return true
    }
}

