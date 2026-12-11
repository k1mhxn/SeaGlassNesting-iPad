import Foundation
import XCTest
@testable import SeaGlassNesting

final class NestingTests: XCTestCase {
    func testSolverPlacesTwoSquaresWithoutOverlap() async throws {
        let square = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 20, y: 0),
            Vec2(x: 20, y: 20),
            Vec2(x: 0, y: 20)
        ])
        let pieces = [
            NestingPiece(id: UUID(), polygon: square),
            NestingPiece(id: UUID(), polygon: square)
        ]

        let result = try await BeamSearchNestSolver().solve(
            pieces: pieces,
            container: RectangularContainer(width: 50, height: 25, edgeMargin: 2),
            options: NestingOptions(
                rotationStepDegrees: 90,
                clearance: 1,
                candidateBudget: 800,
                beamWidth: 6
            )
        )

        XCTAssertTrue(result.allPiecesPlaced)
        guard result.placements.count == 2 else {
            XCTFail("Expected two placements, received \(result.placements.count).")
            return
        }
        let first = result.placements[0].worldPolygon
        let second = result.placements[1].worldPolygon
        XCTAssertFalse(PolygonGeometry.interiorsOverlap(first, second))
        XCTAssertGreaterThanOrEqual(PolygonGeometry.minimumDistance(between: first, and: second), 1 - 1e-7)
    }

    func testSolverNeverReportsAnIncompleteLayoutAsComplete() async throws {
        let square = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 20, y: 0),
            Vec2(x: 20, y: 20),
            Vec2(x: 0, y: 20)
        ])
        let pieces = (0..<3).map { _ in
            NestingPiece(id: UUID(), polygon: square)
        }

        let result = try await BeamSearchNestSolver().solve(
            pieces: pieces,
            container: RectangularContainer(width: 50, height: 25, edgeMargin: 2),
            options: NestingOptions(
                rotationStepDegrees: 90,
                clearance: 1,
                candidateBudget: 2_400,
                beamWidth: 6
            )
        )

        XCTAssertFalse(result.allPiecesPlaced)
        XCTAssertLessThan(result.placements.count, pieces.count)
    }
}
