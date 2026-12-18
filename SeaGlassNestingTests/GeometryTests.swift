import XCTest
@testable import SeaGlassNesting

final class GeometryTests: XCTestCase {
    func testConvexMinkowskiNFPForEqualSquares() throws {
        let square = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 10, y: 0),
            Vec2(x: 10, y: 10),
            Vec2(x: 0, y: 10)
        ])

        let nfp = try NoFitPolygon.build(fixed: square, moving: square)
        XCTAssertEqual(nfp.cells.count, 1)
        XCTAssertEqual(nfp.cells[0].bounds.min.x, -10, accuracy: 1e-8)
        XCTAssertEqual(nfp.cells[0].bounds.min.y, -10, accuracy: 1e-8)
        XCTAssertEqual(nfp.cells[0].bounds.max.x, 10, accuracy: 1e-8)
        XCTAssertEqual(nfp.cells[0].bounds.max.y, 10, accuracy: 1e-8)
        XCTAssertTrue(nfp.contains(relativeTranslation: .zero))
        XCTAssertFalse(nfp.contains(relativeTranslation: Vec2(x: 10, y: 0)))
        XCTAssertFalse(nfp.contains(relativeTranslation: Vec2(x: 11, y: 0)))
    }

    func testEarClippingPreservesConcaveArea() throws {
        let lShape = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 30, y: 0),
            Vec2(x: 30, y: 10),
            Vec2(x: 10, y: 10),
            Vec2(x: 10, y: 30),
            Vec2(x: 0, y: 30)
        ])

        let cells = try ConvexDecomposition.decompose(lShape)
        XCTAssertGreaterThan(cells.count, 1)
        XCTAssertEqual(cells.reduce(0) { $0 + $1.area }, lShape.area, accuracy: 1e-8)
        XCTAssertTrue(cells.allSatisfy { ConvexDecomposition.isConvex($0) })
    }

    func testConcaveNFPContainsEveryPairwiseMinkowskiCell() throws {
        let fixed = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 30, y: 0),
            Vec2(x: 30, y: 10),
            Vec2(x: 10, y: 10),
            Vec2(x: 10, y: 30),
            Vec2(x: 0, y: 30)
        ])
        let moving = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 9, y: 0),
            Vec2(x: 5, y: 8)
        ])

        let fixedCells = try ConvexDecomposition.decompose(fixed)
        let movingCells = try ConvexDecomposition.decompose(moving)
        let nfp = try NoFitPolygon.build(fixed: fixed, moving: moving)

        XCTAssertEqual(nfp.cells.count, fixedCells.count * movingCells.count)
        XCTAssertTrue(nfp.cells.allSatisfy { ConvexDecomposition.isConvex($0) })
        XCTAssertTrue(nfp.contains(relativeTranslation: Vec2(x: 4, y: 4)))
        XCTAssertFalse(nfp.contains(relativeTranslation: Vec2(x: 50, y: 50)))
    }

    func testSelfIntersectingContourIsRejected() {
        let bowTie = Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: 10, y: 10),
            Vec2(x: 0, y: 10),
            Vec2(x: 10, y: 0)
        ])
        XCTAssertThrowsError(try bowTie.validated())
    }

    func testMultiViewContourFusionChoosesRepeatableMetricOutline() throws {
        let reference = rectangle(width: 42, height: 27)
        let shifted = reference.translated(by: Vec2(x: 0.6, y: -0.4))
        let slightlyNoisy = Polygon2D(vertices: [
            Vec2(x: -0.3, y: 0.2),
            Vec2(x: 42.4, y: -0.1),
            Vec2(x: 42.1, y: 27.3),
            Vec2(x: 0.1, y: 26.8)
        ])
        // Simulates a long shadow/reflection mistakenly attached in one view.
        let shadowOutlier = rectangle(width: 67, height: 31)

        let medoid = try XCTUnwrap(
            MultiViewContourFusion.medoid(
                of: [reference, shifted, slightlyNoisy, shadowOutlier]
            )
        )
        let repeatableDistance = MultiViewContourFusion.symmetricBoundaryDistance(
            medoid,
            reference
        )
        let outlierDistance = MultiViewContourFusion.symmetricBoundaryDistance(
            medoid,
            shadowOutlier
        )

        XCTAssertLessThan(repeatableDistance, 1.5)
        XCTAssertGreaterThan(outlierDistance, 10)
    }

    func testMultiViewContourDistanceUsesPhysicalMillimetres() {
        let outline = rectangle(width: 35, height: 22)
        let displaced = outline.translated(by: Vec2(x: 3, y: 0))

        XCTAssertEqual(
            MultiViewContourFusion.symmetricBoundaryDistance(outline, displaced),
            3,
            accuracy: 1e-8
        )
    }

    private func rectangle(width: Double, height: Double) -> Polygon2D {
        Polygon2D(vertices: [
            Vec2(x: 0, y: 0),
            Vec2(x: width, y: 0),
            Vec2(x: width, y: height),
            Vec2(x: 0, y: height)
        ])
    }
}
