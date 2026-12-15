import ARKit
import AVFoundation
import CoreImage
import Foundation
import ImageIO
import SceneKit
import simd
import SwiftUI
import Vision

@MainActor
final class ARKitCaptureService: NSObject, ExperienceCaptureService {
    let sourceName = "책상 직접 인식 · LiDAR + RGB"
    let isDemo = false
    let session = ARSession()

    var viewportSize = CGSize(width: 1_024, height: 768)
    private var hasStarted = false

    func prepare() async throws {
        guard ARWorldTrackingConfiguration.isSupported,
              ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
            throw ExperienceServiceError.lidarUnsupported
        }

        let cameraAllowed = await requestCameraPermission()
        guard cameraAllowed else { throw ExperienceServiceError.captureUnavailable }

        if !hasStarted {
            let configuration = ARWorldTrackingConfiguration()
            configuration.worldAlignment = .gravity
            configuration.planeDetection = [.horizontal]
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                configuration.frameSemantics.insert(.smoothedSceneDepth)
            } else {
                configuration.frameSemantics.insert(.sceneDepth)
            }
            configuration.environmentTexturing = .none
            session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
            hasStarted = true
        }

        // Give a newly started session a short opportunity to produce its first
        // synchronized RGB/depth frame. Plane readiness is checked again at capture.
        for _ in 0..<20 where session.currentFrame == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard session.currentFrame != nil else { throw ExperienceServiceError.captureUnavailable }
    }

    func capture(configuration: ExperienceConfiguration) async throws -> RecognitionDraft {
        try await prepare()
        let (frame, plane) = try await captureReadyFrame()
        guard let depth = frame.smoothedSceneDepth ?? frame.sceneDepth else {
            throw ExperienceServiceError.trackingNotReady
        }

        let orientation = Self.interfaceOrientation
        let quality = DepthQualityEvaluator.evaluate(depth)
        let viewport = viewportSize
        let expectedCount = configuration.expectedPieceCount
        let planeTransform = plane.transform
        let draft = try await Task.detached(priority: .userInitiated) {
            try VisionSeaGlassAnalyzer().analyze(
                frame: frame,
                planeTransform: planeTransform,
                interfaceOrientation: orientation,
                viewportSize: viewport,
                depthQuality: quality,
                expectedPieceCount: expectedCount,
                maximumPieceCount: min(20, expectedCount + 4)
            )
        }.value
        pause()
        return draft
    }

    /// Waits briefly for a normal-tracking frame and deliberately prefers the
    /// nearby horizontal surface. This avoids using a large floor anchor when
    /// the sea glass is actually spread on a desk above it.
    private func captureReadyFrame() async throws -> (ARFrame, ARPlaneAnchor) {
        for _ in 0..<24 {
            try Task.checkCancellation()
            if let frame = session.currentFrame,
               case .normal = frame.camera.trackingState,
               (frame.smoothedSceneDepth ?? frame.sceneDepth) != nil,
               let plane = Self.bestDeskPlane(in: frame) {
                return (frame, plane)
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        guard let frame = session.currentFrame else {
            throw ExperienceServiceError.captureUnavailable
        }
        guard case .normal = frame.camera.trackingState else {
            throw ExperienceServiceError.trackingNotReady
        }
        throw ExperienceServiceError.noStablePlane
    }

    private static func bestDeskPlane(in frame: ARFrame) -> ARPlaneAnchor? {
        let cameraPosition = SIMD3<Float>(
            frame.camera.transform.columns.3.x,
            frame.camera.transform.columns.3.y,
            frame.camera.transform.columns.3.z
        )
        let planes = frame.anchors.compactMap { $0 as? ARPlaneAnchor }.filter { plane in
            guard plane.alignment == .horizontal else { return false }
            let area = plane.planeExtent.width * plane.planeExtent.height
            let position = SIMD3<Float>(
                plane.transform.columns.3.x,
                plane.transform.columns.3.y,
                plane.transform.columns.3.z
            )
            let distance = simd_distance(cameraPosition, position)
            return area >= 0.015 && distance >= 0.18 && distance <= 1.6
        }

        return planes.max { lhs, rhs in
            deskPlaneScore(lhs, cameraPosition: cameraPosition)
                < deskPlaneScore(rhs, cameraPosition: cameraPosition)
        }
    }

    private static func deskPlaneScore(
        _ plane: ARPlaneAnchor,
        cameraPosition: SIMD3<Float>
    ) -> Float {
        let position = SIMD3<Float>(
            plane.transform.columns.3.x,
            plane.transform.columns.3.y,
            plane.transform.columns.3.z
        )
        let distance = simd_distance(cameraPosition, position)
        let area = plane.planeExtent.width * plane.planeExtent.height
        let tableBonus: Float = plane.classification == .table ? 8 : 0
        let floorPenalty: Float = plane.classification == .floor ? 6 : 0
        return tableBonus - floorPenalty + min(area, 0.8) * 2.5 - distance * 1.8
    }

    func pause() {
        session.pause()
        hasStarted = false
    }

    private func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    private static var interfaceOrientation: UIInterfaceOrientation {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .interfaceOrientation ?? .landscapeRight
    }
}

struct ARCameraPreview: UIViewRepresentable {
    let service: ARKitCaptureService

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = service.session
        view.scene = SCNScene()
        view.automaticallyUpdatesLighting = false
        view.contentMode = .scaleAspectFill
        Task { try? await service.prepare() }
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        service.viewportSize = CGSize(
            width: max(1, view.bounds.width),
            height: max(1, view.bounds.height)
        )
    }
}

private enum DepthQualityEvaluator {
    static func evaluate(_ data: ARDepthData) -> Double {
        let depthRatio = validDepthRatio(data.depthMap)
        guard let confidenceMap = data.confidenceMap else { return depthRatio * 0.8 }
        let confidenceRatio = mediumOrHighRatio(confidenceMap)
        return max(0, min(1, depthRatio * 0.45 + confidenceRatio * 0.55))
    }

    private static func validDepthRatio(_ buffer: CVPixelBuffer) -> Double {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowStride = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float32>.stride
        let pixels = base.assumingMemoryBound(to: Float32.self)
        var valid = 0
        var total = 0
        for y in stride(from: height / 8, to: height * 7 / 8, by: 3) {
            for x in stride(from: width / 8, to: width * 7 / 8, by: 3) {
                let value = pixels[y * rowStride + x]
                total += 1
                if value.isFinite, value >= 0.25, value <= 1.5 { valid += 1 }
            }
        }
        return total == 0 ? 0 : Double(valid) / Double(total)
    }

    private static func mediumOrHighRatio(_ buffer: CVPixelBuffer) -> Double {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8 else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var accepted = 0
        var total = 0
        for y in stride(from: height / 8, to: height * 7 / 8, by: 3) {
            for x in stride(from: width / 8, to: width * 7 / 8, by: 3) {
                total += 1
                if pixels[y * bytesPerRow + x] >= UInt8(ARConfidenceLevel.medium.rawValue) { accepted += 1 }
            }
        }
        return total == 0 ? 0 : Double(accepted) / Double(total)
    }
}

private struct VisionSeaGlassAnalyzer {
    private struct ContourPass {
        let image: CIImage
        let contrast: Float
        let detectsDarkOnLight: Bool
        let reliability: Double
    }

    private struct ContourCandidate {
        let polygon: Polygon2D
        let imageBounds: BoundingBox2D
        let score: Double
    }

    func analyze(
        frame: ARFrame,
        planeTransform: simd_float4x4,
        interfaceOrientation: UIInterfaceOrientation,
        viewportSize: CGSize,
        depthQuality: Double,
        expectedPieceCount: Int,
        maximumPieceCount: Int
    ) throws -> RecognitionDraft {
        let sourceImage = CIImage(cvPixelBuffer: frame.capturedImage)
        let neutralImage = sourceImage.applyingFilter(
            "CIColorControls",
            parameters: [
                kCIInputSaturationKey: 0.35,
                kCIInputContrastKey: 1.18,
                kCIInputBrightnessKey: 0.01
            ]
        )
        let detailImage = neutralImage
            .applyingFilter(
                "CIUnsharpMask",
                parameters: [kCIInputRadiusKey: 2.0, kCIInputIntensityKey: 0.85]
            )
        let edgeImage = sourceImage
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 2.4])
            .applyingFilter(
                "CIColorControls",
                parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 1.55]
            )
        let passes = [
            ContourPass(image: neutralImage, contrast: 1.15, detectsDarkOnLight: true, reliability: 1.00),
            ContourPass(image: neutralImage, contrast: 1.15, detectsDarkOnLight: false, reliability: 0.98),
            ContourPass(image: detailImage, contrast: 1.65, detectsDarkOnLight: true, reliability: 0.94),
            ContourPass(image: detailImage, contrast: 1.65, detectsDarkOnLight: false, reliability: 0.92),
            // Transparent and translucent glass is often visible as a refracted
            // edge rather than a reliable LiDAR return. This pass recovers it.
            ContourPass(image: edgeImage, contrast: 1.30, detectsDarkOnLight: false, reliability: 0.84)
        ]

        let displayTransform = frame.displayTransform(
            for: interfaceOrientation,
            viewportSize: viewportSize
        )
        let basisCenter = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let basisOffset = max(80, min(viewportSize.width, viewportSize.height) * 0.20)
        guard
            let basisOrigin = frame.camera.unprojectPoint(
                basisCenter,
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            ),
            let basisRight = frame.camera.unprojectPoint(
                CGPoint(x: basisCenter.x + basisOffset, y: basisCenter.y),
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            ),
            let basisDown = frame.camera.unprojectPoint(
                CGPoint(x: basisCenter.x, y: basisCenter.y + basisOffset),
                ontoPlane: planeTransform,
                orientation: interfaceOrientation,
                viewportSize: viewportSize
            )
        else {
            throw ExperienceServiceError.noStablePlane
        }
        let rightVector = basisRight - basisOrigin
        guard simd_length_squared(rightVector) > 1e-8 else {
            throw ExperienceServiceError.noStablePlane
        }
        let screenRightAxis = simd_normalize(rightVector)
        let downVector = basisDown - basisOrigin
        let orthogonalDown = downVector - screenRightAxis * simd_dot(downVector, screenRightAxis)
        guard simd_length_squared(orthogonalDown) > 1e-8 else {
            throw ExperienceServiceError.noStablePlane
        }
        let screenDownAxis = simd_normalize(orthogonalDown)
        var candidates: [ContourCandidate] = []
        for pass in passes {
            let passContours = try contours(in: pass)
            for contour in passContours {
                guard contour.pointCount >= 8,
                      let approximation = try? contour.polygonApproximation(epsilon: 0.007) else {
                    continue
                }
                let visionPoints = approximation.normalizedPath.linearizedPoints
                guard visionPoints.count >= 3 else { continue }

                let imageBounds = BoundingBox2D(points: visionPoints.map { Vec2(x: $0.x, y: $0.y) })
                let imageCenter = imageBounds.center
                guard imageBounds.width >= 0.012,
                      imageBounds.height >= 0.012,
                      imageBounds.width <= 0.38,
                      imageBounds.height <= 0.38,
                      imageBounds.area >= 0.00018,
                      imageBounds.area <= 0.10,
                      imageCenter.x >= 0.10,
                      imageCenter.x <= 0.90,
                      imageCenter.y >= 0.10,
                      imageCenter.y <= 0.90 else {
                    continue
                }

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
                guard metricPoints.count >= 3 else { continue }

                let metricPolygon = PolygonGeometry.cleaned(Polygon2D(vertices: metricPoints))
                guard (try? metricPolygon.validated()) != nil else { continue }
                let bounds = metricPolygon.bounds
                guard bounds.width >= 6, bounds.height >= 6,
                      bounds.width <= 100, bounds.height <= 100,
                      metricPolygon.area >= 25,
                      metricPolygon.area / max(1, bounds.area) >= 0.22 else { continue }

                let compactness = min(bounds.width, bounds.height) / max(bounds.width, bounds.height)
                let centerDistance = hypot(imageCenter.x - 0.5, imageCenter.y - 0.5)
                let centerScore = max(0, 1 - centerDistance / 0.62)
                let fillScore = min(1, metricPolygon.area / max(1, bounds.area * 0.72))
                let score = pass.reliability * 0.42
                    + compactness * 0.18
                    + centerScore * 0.16
                    + fillScore * 0.16
                    + min(1, Double(visionPoints.count) / 16) * 0.08
                merge(
                    ContourCandidate(polygon: metricPolygon, imageBounds: imageBounds, score: score),
                    into: &candidates
                )
            }
        }

        let colors = SeaGlassColorToken.allCases
        let selectedCandidates = candidates
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.03 { return lhs.score > rhs.score }
                return lhs.polygon.area > rhs.polygon.area
            }
            .prefix(maximumPieceCount)

        var pieces = selectedCandidates.enumerated().map { index, candidate in
            let bounds = candidate.polygon.bounds
            let normalized = candidate.polygon.vertices.map {
                NormalizedPoint(
                    x: ($0.x - bounds.min.x) / max(0.001, bounds.width),
                    y: ($0.y - bounds.min.y) / max(0.001, bounds.height)
                )
            }
            let confidence = max(
                0.35,
                min(0.99, 0.42 + depthQuality * 0.25 + candidate.score * 0.32)
            )
            return RecognizedSeaGlass(
                label: "바다유리 \(index + 1)",
                size: MillimeterSize(width: bounds.width, height: bounds.height),
                outline: normalized,
                confidence: confidence,
                color: colors[index % colors.count]
            )
        }

        pieces.sort { ($0.size.width * $0.size.height) > ($1.size.width * $1.size.height) }
        for index in pieces.indices { pieces[index].label = "바다유리 \(index + 1)" }
        guard !pieces.isEmpty else { throw ExperienceServiceError.noContours }

        let millimetersPerPointX = Double(simd_length(rightVector)) * 1_000 / Double(basisOffset)
        let millimetersPerPointY = Double(simd_length(orthogonalDown)) * 1_000 / Double(basisOffset)
        let measuredArea = MillimeterSize(
            width: Double(viewportSize.width) * 0.88 * millimetersPerPointX,
            height: Double(viewportSize.height) * 0.88 * millimetersPerPointY
        )

        return RecognitionDraft(
            pieces: pieces,
            measuredArea: measuredArea,
            capturedAt: Date(),
            sourceDescription: "목표 \(expectedPieceCount)개 · 책상 평면 실측 · LiDAR 품질 \(Int((depthQuality * 100).rounded()))% · RGB 다중 윤곽"
        )
    }

    private func contours(in pass: ContourPass) throws -> [VNContour] {
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = pass.contrast
        request.detectsDarkOnLight = pass.detectsDarkOnLight
        request.maximumImageDimension = 1_024
        request.regionOfInterest = CGRect(x: 0.06, y: 0.06, width: 0.88, height: 0.88)

        let handler = VNImageRequestHandler(ciImage: pass.image, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results?.first?.topLevelContours ?? []
    }

    private func merge(_ candidate: ContourCandidate, into candidates: inout [ContourCandidate]) {
        if let index = candidates.firstIndex(where: { isDuplicate(candidate, $0) }) {
            let current = candidates[index]
            let candidatePriority = candidate.score + log(max(1, candidate.polygon.area)) * 0.01
            let currentPriority = current.score + log(max(1, current.polygon.area)) * 0.01
            if candidatePriority > currentPriority {
                candidates[index] = candidate
            }
        } else {
            candidates.append(candidate)
        }
    }

    private func isDuplicate(_ lhs: ContourCandidate, _ rhs: ContourCandidate) -> Bool {
        let intersectionWidth = max(
            0,
            min(lhs.imageBounds.max.x, rhs.imageBounds.max.x)
                - max(lhs.imageBounds.min.x, rhs.imageBounds.min.x)
        )
        let intersectionHeight = max(
            0,
            min(lhs.imageBounds.max.y, rhs.imageBounds.max.y)
                - max(lhs.imageBounds.min.y, rhs.imageBounds.min.y)
        )
        let intersectionArea = intersectionWidth * intersectionHeight
        let overlap = intersectionArea / max(1e-9, min(lhs.imageBounds.area, rhs.imageBounds.area))
        if overlap >= 0.62 { return true }

        let centerDistance = lhs.imageBounds.center.distance(to: rhs.imageBounds.center)
        let referenceSize = max(
            1e-6,
            min(
                min(lhs.imageBounds.width, lhs.imageBounds.height),
                min(rhs.imageBounds.width, rhs.imageBounds.height)
            )
        )
        return centerDistance < referenceSize * 0.22
            && abs(lhs.imageBounds.width - rhs.imageBounds.width) < referenceSize * 0.30
            && abs(lhs.imageBounds.height - rhs.imageBounds.height) < referenceSize * 0.30
    }
}

private extension CGPath {
    var linearizedPoints: [CGPoint] {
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
        if points.count > 24 {
            let step = max(1, points.count / 24)
            return stride(from: 0, to: points.count, by: step).map { points[$0] }
        }
        return points
    }
}
