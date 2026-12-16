import ARKit
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import simd
import UIKit
import Vision

/// Detects colored sea glass only. AI is deliberately confined to foreground
/// instance segmentation; physical dimensions still come from ARKit/LiDAR and
/// nesting remains entirely in the NFP/Minkowski geometry core.
struct VisionSeaGlassAnalyzer {
    struct Analysis {
        let draft: RecognitionDraft
        let averageConfidence: Double
        let sensorSupportedCount: Int

        func selectionScore(expectedCount: Int) -> Double {
            let count = draft.pieces.count
            // Count is only a modest recall hint. It must never overpower mask
            // confidence and invent extra pieces merely to match an operator
            // setting that may not match a quick test scene.
            let recallReward = Double(min(count, expectedCount)) * 0.07
            let excessPenalty = Double(max(0, count - expectedCount)) * 0.16
            return recallReward - excessPenalty
                + averageConfidence
                + Double(sensorSupportedCount) * 0.06
        }
    }

    private enum CandidateSource: Hashable {
        case aiForeground
        case lidarHeight
        case coloredGlass
        case refractedEdge

        var reliability: Double {
            switch self {
            case .aiForeground: 1.00
            case .lidarHeight: 0.96
            case .coloredGlass: 0.94
            case .refractedEdge: 0.62
            }
        }
    }

    private struct Candidate {
        var polygon: Polygon2D
        var imageBounds: BoundingBox2D
        var score: Double
        var fillRatio: Double
        var sources: Set<CandidateSource>

        var effectiveScore: Double {
            score + min(0.20, Double(max(0, sources.count - 1)) * 0.075)
        }

        var isSensorSupported: Bool {
            sources.contains(.lidarHeight) || sources.contains(.coloredGlass)
        }

        var isEdgeOnly: Bool {
            sources == [.refractedEdge]
        }

        var selectionPriority: Double {
            effectiveScore + (isSensorSupported ? 0.14 : 0)
        }
    }

    func analyze(
        frame: ARFrame,
        planeTransform: simd_float4x4,
        interfaceOrientation: UIInterfaceOrientation,
        viewportSize: CGSize,
        depthQuality: Double,
        expectedPieceCount: Int,
        maximumPieceCount: Int,
        planeSource: String
    ) throws -> Analysis {
        let sourceImage = CIImage(cvPixelBuffer: frame.capturedImage)
        let projection = try MetricProjection(
            frame: frame,
            planeTransform: planeTransform,
            interfaceOrientation: interfaceOrientation,
            viewportSize: viewportSize
        )

        var candidates: [Candidate] = []

        // Apple Vision's on-device class-agnostic AI supplies one mask per
        // noticeable foreground instance. No image leaves the iPad.
        if let groups = try? foregroundInstanceContours(in: sourceImage) {
            for group in groups {
                appendCandidates(
                    from: group,
                    source: .aiForeground,
                    projection: projection,
                    into: &candidates
                )
            }
        }

        // Every physical piece used by the booth is colored. A robust color
        // residual mask therefore separates tinted transparent/translucent and
        // opaque glass while suppressing neutral desk scratches and shadows.
        if let mask = try? ColoredGlassMaskBuilder.makeMask(from: sourceImage),
           let contours = try? maskContours(in: mask) {
            appendCandidates(
                from: contours,
                source: .coloredGlass,
                projection: projection,
                into: &candidates
            )
        }

        // Opaque and many translucent pieces produce a reliable positive height
        // above the desk. Transparent pieces may not, so this is supporting
        // evidence rather than a mandatory condition.
        if let depth = frame.smoothedSceneDepth ?? frame.sceneDepth,
           let mask = DepthObjectMaskBuilder.makeMask(
               frame: frame,
               depth: depth,
               deskHeight: planeTransform.columns.3.y
           ),
           let contours = try? maskContours(in: mask) {
            appendCandidates(
                from: contours,
                source: .lidarHeight,
                projection: projection,
                into: &candidates
            )
        }

        // A closed refracted edge can recover very transparent tinted glass.
        // Its strict fill requirement prevents internal corners and L-shaped
        // shadows from becoming standalone pieces.
        if let contours = try? refractedEdgeContours(in: sourceImage) {
            appendCandidates(
                from: contours,
                source: .refractedEdge,
                projection: projection,
                into: &candidates
            )
        }

        let selected = selectCandidates(
            candidates,
            maximumPieceCount: maximumPieceCount
        )
        guard !selected.isEmpty else { throw ExperienceServiceError.noContours }

        let colors = SeaGlassColorToken.allCases
        var piecesWithConfidence: [(piece: RecognizedSeaGlass, confidence: Double, area: Double)] = []
        for (index, candidate) in selected.enumerated() {
            let bounds = candidate.polygon.bounds
            let outline = candidate.polygon.vertices.map {
                NormalizedPoint(
                    x: ($0.x - bounds.min.x) / max(0.001, bounds.width),
                    y: ($0.y - bounds.min.y) / max(0.001, bounds.height)
                )
            }
            let sourceSupport = min(0.18, Double(candidate.sources.count - 1) * 0.07)
            let confidence = max(
                0.38,
                min(0.995, 0.40 + candidate.effectiveScore * 0.37 + depthQuality * 0.08 + sourceSupport)
            )
            piecesWithConfidence.append(
                (
                    RecognizedSeaGlass(
                        label: "바다유리 \(index + 1)",
                        size: MillimeterSize(width: bounds.width, height: bounds.height),
                        outline: outline,
                        confidence: confidence,
                        color: colors[index % colors.count]
                    ),
                    confidence,
                    candidate.polygon.area
                )
            )
        }

        piecesWithConfidence.sort { $0.area > $1.area }
        for index in piecesWithConfidence.indices {
            piecesWithConfidence[index].piece.label = "바다유리 \(index + 1)"
        }
        let pieces = piecesWithConfidence.map { $0.piece }
        let averageConfidence = piecesWithConfidence.map { $0.confidence }.reduce(0, +)
            / Double(max(1, piecesWithConfidence.count))
        let aiCount = selected.filter { $0.sources.contains(.aiForeground) }.count
        let sensorSupportedCount = selected.filter(\.isSensorSupported).count

        return Analysis(
            draft: RecognitionDraft(
                pieces: pieces,
                measuredArea: projection.measuredArea,
                capturedAt: Date(),
                sourceDescription: "목표 \(expectedPieceCount)개 · 온디바이스 AI \(aiCount)개 · \(planeSource) 실측 · LiDAR 품질 \(Int((depthQuality * 100).rounded()))% · 색상 센서융합"
            ),
            averageConfidence: averageConfidence,
            sensorSupportedCount: sensorSupportedCount
        )
    }

    private func foregroundInstanceContours(in image: CIImage) throws -> [[VNContour]] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else { return [] }

        var groups: [[VNContour]] = []
        for instance in observation.allInstances {
            let mask = try observation.generateMask(forInstances: IndexSet(integer: instance))
            let contours = try maskContours(in: mask)
            if !contours.isEmpty { groups.append(contours) }
        }
        return groups
    }

    private func maskContours(in mask: CVPixelBuffer) throws -> [VNContour] {
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.0
        request.detectsDarkOnLight = false
        request.maximumImageDimension = 1_024
        request.regionOfInterest = CGRect(x: 0.055, y: 0.055, width: 0.89, height: 0.89)
        let handler = VNImageRequestHandler(cvPixelBuffer: mask, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results?.first?.topLevelContours ?? []
    }

    private func refractedEdgeContours(in image: CIImage) throws -> [VNContour] {
        let edgeImage = image
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 1.9])
            .applyingFilter(
                "CIColorControls",
                parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 1.35]
            )
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.15
        request.detectsDarkOnLight = false
        request.maximumImageDimension = 1_024
        request.regionOfInterest = CGRect(x: 0.055, y: 0.055, width: 0.89, height: 0.89)
        let handler = VNImageRequestHandler(ciImage: edgeImage, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results?.first?.topLevelContours ?? []
    }

    private func appendCandidates(
        from contours: [VNContour],
        source: CandidateSource,
        projection: MetricProjection,
        into candidates: inout [Candidate]
    ) {
        for contour in contours {
            guard contour.pointCount >= 4,
                  let approximation = try? contour.polygonApproximation(epsilon: 0.006) else {
                continue
            }
            let visionPoints = approximation.normalizedPath.recognitionPoints
            guard visionPoints.count >= 3, visionPoints.count <= 80 else { continue }

            let imageBounds = BoundingBox2D(
                points: visionPoints.map { Vec2(x: $0.x, y: $0.y) }
            )
            let imageCenter = imageBounds.center
            guard imageBounds.width >= 0.010,
                  imageBounds.height >= 0.010,
                  imageBounds.width <= 0.42,
                  imageBounds.height <= 0.42,
                  imageBounds.area >= 0.00014,
                  imageBounds.area <= 0.115,
                  imageCenter.x >= 0.075,
                  imageCenter.x <= 0.925,
                  imageCenter.y >= 0.075,
                  imageCenter.y <= 0.925,
                  let metricPolygon = projection.metricPolygon(for: visionPoints),
                  (try? metricPolygon.validated()) != nil else {
                continue
            }

            let bounds = metricPolygon.bounds
            let fillRatio = metricPolygon.area / max(1, bounds.area)
            let minimumFill = source == .refractedEdge ? 0.50 : 0.34
            guard bounds.width >= 5,
                  bounds.height >= 5,
                  bounds.width <= 105,
                  bounds.height <= 105,
                  metricPolygon.area >= 22,
                  fillRatio >= minimumFill else {
                continue
            }

            let centerDistance = hypot(imageCenter.x - 0.5, imageCenter.y - 0.5)
            let centerScore = max(0, 1 - centerDistance / 0.68)
            let sizePlausibility = min(1, metricPolygon.area / 180)
            let score = source.reliability * 0.53
                + min(1, fillRatio / 0.78) * 0.24
                + centerScore * 0.10
                + sizePlausibility * 0.08
                + min(1, Double(visionPoints.count) / 14) * 0.05

            merge(
                Candidate(
                    polygon: metricPolygon,
                    imageBounds: imageBounds,
                    score: score,
                    fillRatio: fillRatio,
                    sources: [source]
                ),
                into: &candidates
            )
        }
    }

    private func merge(_ candidate: Candidate, into candidates: inout [Candidate]) {
        guard let index = candidates.firstIndex(where: { isDuplicate(candidate, $0) }) else {
            candidates.append(candidate)
            return
        }

        let current = candidates[index]
        var sources = current.sources
        sources.formUnion(candidate.sources)
        let preferred = candidate.score > current.score ? candidate : current
        candidates[index] = Candidate(
            polygon: preferred.polygon,
            imageBounds: preferred.imageBounds,
            score: max(current.score, candidate.score),
            fillRatio: preferred.fillRatio,
            sources: sources
        )
    }

    private func selectCandidates(
        _ candidates: [Candidate],
        maximumPieceCount: Int
    ) -> [Candidate] {
        // The booth only uses colored glass, so a refracted edge is never
        // allowed to create a piece by itself. It can only reinforce an AI,
        // color, or LiDAR candidate. This is what removes the former L-shaped
        // shadow/internal-edge false positives.
        let pool = candidates.filter { !$0.isEdgeOnly }
            .sorted {
                if abs($0.selectionPriority - $1.selectionPriority) > 0.025 {
                    return $0.selectionPriority > $1.selectionPriority
                }
                return $0.polygon.area > $1.polygon.area
            }

        var selected: [Candidate] = []
        for candidate in pool {
            guard selected.allSatisfy({ duplicateOverlap(candidate, $0) < 0.30 }) else { continue }
            selected.append(candidate)
            if selected.count == maximumPieceCount { break }
        }
        return selected
    }

    private func isDuplicate(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        let overlap = duplicateOverlap(lhs, rhs)
        guard overlap >= 0.52 else { return false }
        let sizeRatio = min(lhs.imageBounds.area, rhs.imageBounds.area)
            / max(1e-9, max(lhs.imageBounds.area, rhs.imageBounds.area))
        let centerDistance = lhs.imageBounds.center.distance(to: rhs.imageBounds.center)
        let referenceSize = max(
            1e-6,
            min(
                min(lhs.imageBounds.width, lhs.imageBounds.height),
                min(rhs.imageBounds.width, rhs.imageBounds.height)
            )
        )
        return sizeRatio >= 0.27 || centerDistance <= referenceSize * 0.34
    }

    private func duplicateOverlap(_ lhs: Candidate, _ rhs: Candidate) -> Double {
        let width = max(
            0,
            min(lhs.imageBounds.max.x, rhs.imageBounds.max.x)
                - max(lhs.imageBounds.min.x, rhs.imageBounds.min.x)
        )
        let height = max(
            0,
            min(lhs.imageBounds.max.y, rhs.imageBounds.max.y)
                - max(lhs.imageBounds.min.y, rhs.imageBounds.min.y)
        )
        return width * height / max(1e-9, min(lhs.imageBounds.area, rhs.imageBounds.area))
    }
}

private struct MetricProjection {
    let frame: ARFrame
    let interfaceOrientation: UIInterfaceOrientation
    let viewportSize: CGSize
    let planeTransform: simd_float4x4
    let displayTransform: CGAffineTransform
    let basisOrigin: SIMD3<Float>
    let screenRightAxis: SIMD3<Float>
    let screenDownAxis: SIMD3<Float>
    let millimetersPerPointX: Double
    let millimetersPerPointY: Double

    init(
        frame: ARFrame,
        planeTransform: simd_float4x4,
        interfaceOrientation: UIInterfaceOrientation,
        viewportSize: CGSize
    ) throws {
        self.frame = frame
        self.interfaceOrientation = interfaceOrientation
        self.viewportSize = viewportSize
        self.planeTransform = planeTransform
        self.displayTransform = frame.displayTransform(
            for: interfaceOrientation,
            viewportSize: viewportSize
        )

        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let offset = max(80, min(viewportSize.width, viewportSize.height) * 0.20)
        guard
            let origin = frame.camera.unprojectPoint(
                center,
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            ),
            let right = frame.camera.unprojectPoint(
                CGPoint(x: center.x + offset, y: center.y),
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            ),
            let down = frame.camera.unprojectPoint(
                CGPoint(x: center.x, y: center.y + offset),
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            )
        else {
            throw ExperienceServiceError.noStablePlane
        }

        let rightVector = right - origin
        guard simd_length_squared(rightVector) > 1e-8 else {
            throw ExperienceServiceError.noStablePlane
        }
        let rightAxis = simd_normalize(rightVector)
        let downVector = down - origin
        let orthogonalDown = downVector - rightAxis * simd_dot(downVector, rightAxis)
        guard simd_length_squared(orthogonalDown) > 1e-8 else {
            throw ExperienceServiceError.noStablePlane
        }

        self.basisOrigin = origin
        self.screenRightAxis = rightAxis
        self.screenDownAxis = simd_normalize(orthogonalDown)
        self.millimetersPerPointX = Double(simd_length(rightVector)) * 1_000 / Double(offset)
        self.millimetersPerPointY = Double(simd_length(orthogonalDown)) * 1_000 / Double(offset)
    }

    var measuredArea: MillimeterSize {
        MillimeterSize(
            width: Double(viewportSize.width) * 0.89 * millimetersPerPointX,
            height: Double(viewportSize.height) * 0.89 * millimetersPerPointY
        )
    }

    func metricPolygon(for visionPoints: [CGPoint]) -> Polygon2D? {
        let metricPoints: [Vec2] = visionPoints.compactMap { point in
            let normalizedImagePoint = CGPoint(x: point.x, y: 1 - point.y)
            let normalizedViewPoint = normalizedImagePoint.applying(displayTransform)
            let viewPoint = CGPoint(
                x: normalizedViewPoint.x * viewportSize.width,
                y: normalizedViewPoint.y * viewportSize.height
            )
            guard let worldPoint = frame.camera.unprojectPoint(
                viewPoint,
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            ) else { return nil }
            let offset = worldPoint - basisOrigin
            return Vec2(
                x: Double(simd_dot(offset, screenRightAxis)) * 1_000,
                y: Double(simd_dot(offset, screenDownAxis)) * 1_000
            )
        }
        guard metricPoints.count >= 3 else { return nil }
        return PolygonGeometry.cleaned(Polygon2D(vertices: metricPoints))
    }
}

private enum ColoredGlassMaskBuilder {
    private struct RGB {
        let r: Double
        let g: Double
        let b: Double

        static func bilinear(
            topLeft: RGB,
            topRight: RGB,
            bottomLeft: RGB,
            bottomRight: RGB,
            x: Double,
            y: Double
        ) -> RGB {
            func interpolate(_ a: Double, _ b: Double, amount: Double) -> Double {
                a + (b - a) * amount
            }
            let top = RGB(
                r: interpolate(topLeft.r, topRight.r, amount: x),
                g: interpolate(topLeft.g, topRight.g, amount: x),
                b: interpolate(topLeft.b, topRight.b, amount: x)
            )
            let bottom = RGB(
                r: interpolate(bottomLeft.r, bottomRight.r, amount: x),
                g: interpolate(bottomLeft.g, bottomRight.g, amount: x),
                b: interpolate(bottomLeft.b, bottomRight.b, amount: x)
            )
            return RGB(
                r: interpolate(top.r, bottom.r, amount: y),
                g: interpolate(top.g, bottom.g, amount: y),
                b: interpolate(top.b, bottom.b, amount: y)
            )
        }
    }

    static func makeMask(from image: CIImage) throws -> CVPixelBuffer {
        let extent = image.extent.integral
        guard extent.width >= 32, extent.height >= 32 else {
            throw ExperienceServiceError.noContours
        }
        let scale = min(1, 512 / max(extent.width, extent.height))
        let width = max(64, Int((extent.width * scale).rounded()))
        let height = max(64, Int((extent.height * scale).rounded()))
        guard let raster = PixelBufferFactory.make(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_32BGRA,
            ioSurfaceBacked: true
        ) else {
            throw ExperienceServiceError.noContours
        }

        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let scaled = normalized.transformed(
            by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))
        )
        CIContext(options: [.cacheIntermediates: false]).render(
            scaled,
            to: raster,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        CVPixelBufferLockBaseAddress(raster, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(raster, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(raster) else {
            throw ExperienceServiceError.noContours
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(raster)
        let pixels = base.assumingMemoryBound(to: UInt8.self)

        func colorAt(x: Int, y: Int) -> RGB {
            let offset = y * bytesPerRow + x * 4
            return RGB(
                r: Double(pixels[offset + 2]),
                g: Double(pixels[offset + 1]),
                b: Double(pixels[offset])
            )
        }

        func medianColor(xRange: Range<Int>, yRange: Range<Int>) -> RGB {
            var red: [Double] = []
            var green: [Double] = []
            var blue: [Double] = []
            for y in stride(from: yRange.lowerBound, to: yRange.upperBound, by: 3) {
                for x in stride(from: xRange.lowerBound, to: xRange.upperBound, by: 3) {
                    let value = colorAt(x: x, y: y)
                    red.append(value.r)
                    green.append(value.g)
                    blue.append(value.b)
                }
            }
            red.sort()
            green.sort()
            blue.sort()
            let middle = max(0, red.count / 2)
            return RGB(r: red[middle], g: green[middle], b: blue[middle])
        }

        let patchX = max(8, width / 7)
        let patchY = max(8, height / 7)
        let insetX = max(2, width / 18)
        let insetY = max(2, height / 18)
        let topLeft = medianColor(
            xRange: insetX..<(insetX + patchX),
            yRange: insetY..<(insetY + patchY)
        )
        let topRight = medianColor(
            xRange: (width - insetX - patchX)..<(width - insetX),
            yRange: insetY..<(insetY + patchY)
        )
        let bottomLeft = medianColor(
            xRange: insetX..<(insetX + patchX),
            yRange: (height - insetY - patchY)..<(height - insetY)
        )
        let bottomRight = medianColor(
            xRange: (width - insetX - patchX)..<(width - insetX),
            yRange: (height - insetY - patchY)..<(height - insetY)
        )

        var mask = BinaryMask(width: width, height: height)
        let roiMinX = Int(Double(width) * 0.055)
        let roiMaxX = Int(Double(width) * 0.945)
        let roiMinY = Int(Double(height) * 0.055)
        let roiMaxY = Int(Double(height) * 0.945)

        for y in roiMinY..<roiMaxY {
            let ny = Double(y) / Double(max(1, height - 1))
            for x in roiMinX..<roiMaxX {
                let nx = Double(x) / Double(max(1, width - 1))
                let actual = colorAt(x: x, y: y)
                let background = RGB.bilinear(
                    topLeft: topLeft,
                    topRight: topRight,
                    bottomLeft: bottomLeft,
                    bottomRight: bottomRight,
                    x: nx,
                    y: ny
                )

                let dr = actual.r - background.r
                let dg = actual.g - background.g
                let db = actual.b - background.b
                let residual = sqrt(dr * dr + dg * dg + db * db)
                let actualChroma = max(actual.r, max(actual.g, actual.b))
                    - min(actual.r, min(actual.g, actual.b))
                let backgroundChroma = max(background.r, max(background.g, background.b))
                    - min(background.r, min(background.g, background.b))
                let actualTotal = max(1, actual.r + actual.g + actual.b)
                let backgroundTotal = max(1, background.r + background.g + background.b)
                let chromaticShift = sqrt(
                    pow(actual.r / actualTotal - background.r / backgroundTotal, 2)
                        + pow(actual.g / actualTotal - background.g / backgroundTotal, 2)
                        + pow(actual.b / actualTotal - background.b / backgroundTotal, 2)
                )

                let coloredTint = actualChroma >= max(10, backgroundChroma + 5)
                    && chromaticShift >= 0.018
                    && residual >= 12
                let changedHue = chromaticShift >= 0.034 && residual >= 18
                let strongColorResidual = residual >= 42 && chromaticShift >= 0.021
                let neutralShadow = dr < -10 && dg < -10 && db < -10
                    && chromaticShift < 0.040
                    && actualChroma < backgroundChroma + 10

                if (coloredTint || changedHue || strongColorResidual) && !neutralShadow {
                    mask[x, y] = 255
                }
            }
        }

        mask = mask.opened(radius: 1).closed(radius: 3)
        mask = mask.filteredComponents(
            minimumPixels: max(24, Int(Double(width * height) * 0.00018)),
            maximumPixels: Int(Double(width * height) * 0.115),
            roi: (roiMinX, roiMaxX, roiMinY, roiMaxY)
        )
        guard let result = mask.pixelBuffer() else {
            throw ExperienceServiceError.noContours
        }
        return result
    }
}

private enum DepthObjectMaskBuilder {
    static func makeMask(
        frame: ARFrame,
        depth: ARDepthData,
        deskHeight: Float
    ) -> CVPixelBuffer? {
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else {
            return nil
        }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        let confidenceMap = depth.confidenceMap
        if let confidenceMap { CVPixelBufferLockBaseAddress(confidenceMap, .readOnly) }
        defer {
            if let confidenceMap { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) }
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
        }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }

        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let depthStride = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float32>.stride
        let depths = base.assumingMemoryBound(to: Float32.self)
        let confidenceBase = confidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let confidences = confidenceBase?.assumingMemoryBound(to: UInt8.self)
        let confidenceStride = confidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        let imageWidth = Float(CVPixelBufferGetWidth(frame.capturedImage))
        let imageHeight = Float(CVPixelBufferGetHeight(frame.capturedImage))
        let scaleX = Float(width) / imageWidth
        let scaleY = Float(height) / imageHeight
        let intrinsics = frame.camera.intrinsics
        let fx = intrinsics.columns.0.x * scaleX
        let fy = intrinsics.columns.1.y * scaleY
        let cx = intrinsics.columns.2.x * scaleX
        let cy = intrinsics.columns.2.y * scaleY
        guard fx > 1, fy > 1 else { return nil }

        var mask = BinaryMask(width: width, height: height)
        let roiMinX = Int(Double(width) * 0.055)
        let roiMaxX = Int(Double(width) * 0.945)
        let roiMinY = Int(Double(height) * 0.055)
        let roiMaxY = Int(Double(height) * 0.945)

        for y in roiMinY..<roiMaxY {
            for x in roiMinX..<roiMaxX {
                if let confidences,
                   confidences[y * confidenceStride + x] < UInt8(ARConfidenceLevel.medium.rawValue) {
                    continue
                }
                let value = depths[y * depthStride + x]
                guard value.isFinite, value >= 0.22, value <= 1.60 else { continue }
                let cameraPoint = SIMD4<Float>(
                    (Float(x) - cx) / fx * value,
                    -(Float(y) - cy) / fy * value,
                    -value,
                    1
                )
                let worldPoint = frame.camera.transform * cameraPoint
                let heightAboveDesk = worldPoint.y - deskHeight
                if heightAboveDesk >= 0.0018, heightAboveDesk <= 0.060 {
                    mask[x, y] = 255
                }
            }
        }

        mask = mask.opened(radius: 1).closed(radius: 2)
        mask = mask.filteredComponents(
            minimumPixels: max(10, Int(Double(width * height) * 0.00012)),
            maximumPixels: Int(Double(width * height) * 0.12),
            roi: (roiMinX, roiMaxX, roiMinY, roiMaxY)
        )
        return mask.pixelBuffer()
    }
}

private struct BinaryMask {
    let width: Int
    let height: Int
    private var storage: [UInt8]

    init(width: Int, height: Int, storage: [UInt8]? = nil) {
        self.width = width
        self.height = height
        self.storage = storage ?? Array(repeating: 0, count: width * height)
    }

    subscript(_ x: Int, _ y: Int) -> UInt8 {
        get { storage[y * width + x] }
        set { storage[y * width + x] = newValue }
    }

    func dilated(radius: Int) -> BinaryMask {
        guard radius > 0 else { return self }
        var output = BinaryMask(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width where self[x, y] != 0 {
                for offsetY in -radius...radius {
                    let targetY = y + offsetY
                    guard targetY >= 0, targetY < height else { continue }
                    for offsetX in -radius...radius {
                        let targetX = x + offsetX
                        guard targetX >= 0, targetX < width else { continue }
                        output[targetX, targetY] = 255
                    }
                }
            }
        }
        return output
    }

    func eroded(radius: Int) -> BinaryMask {
        guard radius > 0 else { return self }
        var output = BinaryMask(width: width, height: height)
        for y in radius..<(height - radius) {
            for x in radius..<(width - radius) where self[x, y] != 0 {
                var survives = true
                for offsetY in -radius...radius where survives {
                    for offsetX in -radius...radius where self[x + offsetX, y + offsetY] == 0 {
                        survives = false
                        break
                    }
                }
                if survives { output[x, y] = 255 }
            }
        }
        return output
    }

    func opened(radius: Int) -> BinaryMask {
        eroded(radius: radius).dilated(radius: radius)
    }

    func closed(radius: Int) -> BinaryMask {
        dilated(radius: radius).eroded(radius: radius)
    }

    func filteredComponents(
        minimumPixels: Int,
        maximumPixels: Int,
        roi: (minX: Int, maxX: Int, minY: Int, maxY: Int)
    ) -> BinaryMask {
        var visited = Array(repeating: false, count: storage.count)
        var output = BinaryMask(width: width, height: height)
        let neighbors = [
            (-1, -1), (0, -1), (1, -1),
            (-1, 0),           (1, 0),
            (-1, 1),  (0, 1),  (1, 1)
        ]

        for y in roi.minY..<roi.maxY {
            for x in roi.minX..<roi.maxX {
                let start = y * width + x
                guard storage[start] != 0, !visited[start] else { continue }
                visited[start] = true
                var stack = [start]
                var component: [Int] = []
                var touchesBoundary = false

                while let index = stack.popLast() {
                    component.append(index)
                    let currentX = index % width
                    let currentY = index / width
                    if currentX <= roi.minX || currentX >= roi.maxX - 1
                        || currentY <= roi.minY || currentY >= roi.maxY - 1 {
                        touchesBoundary = true
                    }
                    for (dx, dy) in neighbors {
                        let nextX = currentX + dx
                        let nextY = currentY + dy
                        guard nextX >= roi.minX, nextX < roi.maxX,
                              nextY >= roi.minY, nextY < roi.maxY else { continue }
                        let next = nextY * width + nextX
                        if storage[next] != 0, !visited[next] {
                            visited[next] = true
                            stack.append(next)
                        }
                    }
                }

                guard !touchesBoundary,
                      component.count >= minimumPixels,
                      component.count <= maximumPixels else { continue }
                for index in component { output.storage[index] = 255 }
            }
        }
        return output
    }

    func pixelBuffer() -> CVPixelBuffer? {
        guard let buffer = PixelBufferFactory.make(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_OneComponent8,
            ioSurfaceBacked: false
        ) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let target = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                target[y * rowBytes + x] = storage[y * width + x]
            }
        }
        return buffer
    }
}

private enum PixelBufferFactory {
    static func make(
        width: Int,
        height: Int,
        pixelFormat: OSType,
        ioSurfaceBacked: Bool
    ) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        var attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        if ioSurfaceBacked {
            attributes[kCVPixelBufferIOSurfacePropertiesKey] = [:] as [String: Any]
        }
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            attributes as CFDictionary,
            &buffer
        )
        return status == kCVReturnSuccess ? buffer : nil
    }
}

private extension CGPath {
    var recognitionPoints: [CGPoint] {
        var points: [CGPoint] = []
        applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint, .addLineToPoint:
                points.append(element.points[0])
            case .addQuadCurveToPoint:
                points.append(element.points[1])
            case .addCurveToPoint:
                points.append(element.points[2])
            case .closeSubpath:
                break
            @unknown default:
                break
            }
        }
        if points.count > 40 {
            let step = max(1, points.count / 40)
            return stride(from: 0, to: points.count, by: step).map { points[$0] }
        }
        return points
    }
}
