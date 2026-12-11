import Foundation

public struct NestingPiece: Identifiable, Sendable {
    public let id: UUID
    public let polygon: Polygon2D

    public init(id: UUID, polygon: Polygon2D) {
        self.id = id
        self.polygon = polygon
    }
}

public enum NestingContainerShape: Equatable, Sendable {
    case rectangle
    case circle
}

public struct NestingContainer: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var edgeMargin: Double
    public var shape: NestingContainerShape

    public init(
        width: Double,
        height: Double,
        edgeMargin: Double,
        shape: NestingContainerShape = .rectangle
    ) {
        self.width = width
        self.height = height
        self.edgeMargin = edgeMargin
        self.shape = shape
    }

    public static func circle(diameter: Double, edgeMargin: Double) -> NestingContainer {
        NestingContainer(
            width: diameter,
            height: diameter,
            edgeMargin: edgeMargin,
            shape: .circle
        )
    }

    public var center: Vec2 {
        Vec2(x: width / 2, y: height / 2)
    }

    public var usableRadius: Double {
        max(0, min(width, height) / 2 - edgeMargin)
    }

    public func contains(_ polygon: Polygon2D, epsilon: Double = 1e-7) -> Bool {
        switch shape {
        case .rectangle:
            let usable = BoundingBox2D(
                min: Vec2(x: edgeMargin, y: edgeMargin),
                max: Vec2(x: width - edgeMargin, y: height - edgeMargin)
            )
            return polygon.vertices.allSatisfy {
                usable.contains($0, margin: -epsilon)
            }
        case .circle:
            let permittedRadius = usableRadius + epsilon
            let permittedRadiusSquared = permittedRadius * permittedRadius
            return polygon.vertices.allSatisfy {
                $0.distanceSquared(to: center) <= permittedRadiusSquared
            }
        }
    }
}

/// Backward-compatible name retained for rectangle-focused callers and tests.
public typealias RectangularContainer = NestingContainer

public struct NestingOptions: Equatable, Sendable {
    public var rotationStepDegrees: Int
    public var clearance: Double
    public var candidateBudget: Int
    public var beamWidth: Int

    public init(
        rotationStepDegrees: Int = 15,
        clearance: Double = 1.5,
        candidateBudget: Int = 960,
        beamWidth: Int = 18
    ) {
        self.rotationStepDegrees = max(1, rotationStepDegrees)
        self.clearance = max(0, clearance)
        self.candidateBudget = max(1, candidateBudget)
        self.beamWidth = max(1, beamWidth)
    }
}

public struct SolverPlacement: Identifiable, Equatable, Sendable {
    public var id: UUID { pieceID }
    public let pieceID: UUID
    public let origin: Vec2
    public let rotationDegrees: Double
    public let polygon: Polygon2D

    public init(
        pieceID: UUID,
        origin: Vec2,
        rotationDegrees: Double,
        polygon: Polygon2D
    ) {
        self.pieceID = pieceID
        self.origin = origin
        self.rotationDegrees = rotationDegrees
        self.polygon = polygon
    }

    public var worldPolygon: Polygon2D { polygon.translated(by: origin) }
}

public struct SolverProgress: Equatable, Sendable {
    public let evaluatedCandidates: Int
    public let candidateBudget: Int
    public let bestPlacements: [SolverPlacement]

    public var fraction: Double {
        min(1, Double(evaluatedCandidates) / Double(max(1, candidateBudget)))
    }
}

public struct SolverResult: Equatable, Sendable {
    public let placements: [SolverPlacement]
    public let evaluatedCandidates: Int
    public let allPiecesPlaced: Bool
}
