import Foundation
import XCTest
@testable import SeaGlassNesting

final class NestingTests: XCTestCase {
    @MainActor
    func testVisitorChoosesTheExactSubsetUsedForNesting() {
        let model = ExperienceModel(
            configuration: .default,
            captureService: DemoCaptureService(),
            nestingService: CoreNestingService()
        )
        let outline = [
            NormalizedPoint(x: 0, y: 0),
            NormalizedPoint(x: 1, y: 0),
            NormalizedPoint(x: 1, y: 1),
            NormalizedPoint(x: 0, y: 1)
        ]
        let first = RecognizedSeaGlass(
            label: "바다유리 1",
            size: MillimeterSize(width: 20, height: 18),
            outline: outline,
            confidence: 0.95,
            color: .aqua,
            isIncluded: false
        )
        let second = RecognizedSeaGlass(
            label: "바다유리 2",
            size: MillimeterSize(width: 16, height: 14),
            outline: outline,
            confidence: 0.94,
            color: .cobalt,
            isIncluded: false
        )
        model.recognitionDraft = RecognitionDraft(
            pieces: [first, second],
            measuredArea: MillimeterSize(width: 300, height: 220),
            capturedAt: Date(),
            sourceDescription: "test"
        )

        XCTAssertFalse(model.hasSelectedPieces)
        model.setAllPiecesIncluded(true)
        XCTAssertEqual(model.includedPieces.map(\.id), [first.id, second.id])

        model.togglePiece(first.id)
        XCTAssertEqual(model.includedPieces.map(\.id), [second.id])
    }

    @MainActor
    func testEveryParticipantReentersTheIntroBeforeCapture() {
        let model = ExperienceModel(
            configuration: .default,
            captureService: DemoCaptureService(),
            nestingService: CoreNestingService()
        )

        model.beginDemoExperience()
        XCTAssertEqual(model.step, .intro)

        model.finishIntro()
        XCTAssertEqual(model.step, .capture)
        XCTAssertTrue(model.captureService.isDemo)

        model.startOver()
        XCTAssertEqual(model.step, .welcome)

        model.beginDemoExperience()
        XCTAssertEqual(model.step, .intro)
    }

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

    func testCircularContainerUsesTheRealRoundBoundary() {
        let container = NestingContainer.circle(diameter: 90, edgeMargin: 3)
        let centeredSquare = Polygon2D(vertices: [
            Vec2(x: 35, y: 35),
            Vec2(x: 55, y: 35),
            Vec2(x: 55, y: 55),
            Vec2(x: 35, y: 55)
        ])
        let cornerSquare = Polygon2D(vertices: [
            Vec2(x: 3, y: 3),
            Vec2(x: 13, y: 3),
            Vec2(x: 13, y: 13),
            Vec2(x: 3, y: 13)
        ])

        XCTAssertTrue(container.contains(centeredSquare))
        XCTAssertFalse(container.contains(cornerSquare))
    }

    func testSolverPacksAllFourMeasuredPiecesInsideCircularCoaster() async throws {
        let sizes = [
            Vec2(x: 25, y: 20),
            Vec2(x: 22, y: 27),
            Vec2(x: 27, y: 19),
            Vec2(x: 19, y: 22)
        ]
        let pieces = sizes.map { size in
            NestingPiece(id: UUID(), polygon: demoPolygon(width: size.x, height: size.y))
        }
        let container = NestingContainer.circle(diameter: 90, edgeMargin: 3)

        let result = try await BeamSearchNestSolver().solve(
            pieces: pieces,
            container: container,
            options: NestingOptions(
                rotationStepDegrees: 45,
                clearance: 1.5,
                candidateBudget: 20_000,
                beamWidth: 16
            )
        )

        XCTAssertTrue(result.allPiecesPlaced)
        XCTAssertEqual(result.placements.count, pieces.count)
        XCTAssertTrue(result.placements.allSatisfy { container.contains($0.worldPolygon) })
    }

    func testSolverIsNotLimitedToFourPieces() async throws {
        let pieces = (0..<6).map { index in
            NestingPiece(
                id: UUID(),
                polygon: demoPolygon(
                    width: 13 + Double(index % 2),
                    height: 12 + Double(index % 3)
                )
            )
        }
        let container = NestingContainer.circle(diameter: 90, edgeMargin: 3)

        let result = try await BeamSearchNestSolver().solve(
            pieces: pieces,
            container: container,
            options: NestingOptions(
                rotationStepDegrees: 90,
                clearance: 1,
                candidateBudget: 20_000,
                beamWidth: 16
            )
        )

        XCTAssertTrue(result.allPiecesPlaced)
        XCTAssertEqual(result.placements.count, 6)
        XCTAssertTrue(result.placements.allSatisfy { container.contains($0.worldPolygon) })
    }

    private func demoPolygon(width: Double, height: Double) -> Polygon2D {
        Polygon2D(vertices: [
            Vec2(x: 0.12 * width, y: 0.18 * height),
            Vec2(x: 0.48 * width, y: 0.03 * height),
            Vec2(x: 0.86 * width, y: 0.16 * height),
            Vec2(x: 0.98 * width, y: 0.55 * height),
            Vec2(x: 0.72 * width, y: 0.93 * height),
            Vec2(x: 0.28 * width, y: 0.98 * height),
            Vec2(x: 0.03 * width, y: 0.63 * height)
        ])
    }
}
