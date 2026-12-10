import Foundation

public struct NestingPiece: Identifiable, Sendable {
    public let id: UUID
    public let polygon: Polygon2D

    public init(id: UUID, polygon: Polygon2D) {
        self.id = id
        self.polygon = polygon
    }
}

public struct RectangularContainer: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var edgeMargin: Double

    public init(width: Double, height: Double, edgeMargin: Double) {
        self.width = width
        self.height = height
        self.edgeMargin = edgeMargin
    }
}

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

