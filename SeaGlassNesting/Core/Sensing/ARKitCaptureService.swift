import ARKit
import AVFoundation
import Foundation
import ImageIO
import SceneKit
import simd
import SwiftUI
import Vision

@MainActor
final class ARKitCaptureService: NSObject, ExperienceCaptureService {
    let sourceName = "LiDAR 평면 + RGB 윤곽"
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
            configuration.frameSemantics.insert(.sceneDepth)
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
        guard let frame = session.currentFrame else { throw ExperienceServiceError.captureUnavailable }

        guard case .normal = frame.camera.trackingState else {
            throw ExperienceServiceError.trackingNotReady
        }
        guard let depth = frame.sceneDepth else { throw ExperienceServiceError.trackingNotReady }

        let horizontalPlanes = frame.anchors.compactMap { $0 as? ARPlaneAnchor }.filter {
            $0.alignment == .horizontal
        }
        guard let plane = horizontalPlanes.max(by: {
            ($0.planeExtent.width * $0.planeExtent.height)
                < ($1.planeExtent.width * $1.planeExtent.height)
        }) else {
            throw ExperienceServiceError.noStablePlane
        }

        let orientation = Self.interfaceOrientation
        let quality = DepthQualityEvaluator.evaluate(depth)
        let analyzer = VisionSeaGlassAnalyzer()
        let draft = try analyzer.analyze(
            frame: frame,
            planeTransform: plane.transform,
            interfaceOrientation: orientation,
            viewportSize: viewportSize,
            depthQuality: quality,
            expectedPieceCount: configuration.expectedPieceCount,
            maximumPieceCount: min(20, configuration.expectedPieceCount + 4)
        )
        pause()
        return draft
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
    func analyze(
        frame: ARFrame,
        planeTransform: simd_float4x4,
        interfaceOrientation: UIInterfaceOrientation,
        viewportSize: CGSize,
        depthQuality: Double,
        expectedPieceCount: Int,
        maximumPieceCount: Int
    ) throws -> RecognitionDraft {
        let request = VNDetectContoursRequest()
        request.contrastAdjustment = 1.5
        request.detectsDarkOnLight = true
        request.maximumImageDimension = 1_024
        request.regionOfInterest = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)

        let handler = VNImageRequestHandler(
            cvPixelBuffer: frame.capturedImage,
            orientation: .up,
            options: [:]
        )
        try handler.perform([request])
        guard let observation = request.results?.first else {
            throw ExperienceServiceError.noContours
        }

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
        let colors = SeaGlassColorToken.allCases

        var pieces: [RecognizedSeaGlass] = []
        for contour in observation.topLevelContours {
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
                  imageBounds.width <= 0.42,
                  imageBounds.height <= 0.42,
                  imageBounds.area >= 0.00018,
                  imageBounds.area <= 0.12,
                  imageCenter.x >= 0.14,
                  imageCenter.x <= 0.86,
                  imageCenter.y >= 0.14,
                  imageCenter.y <= 0.86 else {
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
                  metricPolygon.area >= 25 else { continue }

            let normalized = metricPolygon.vertices.map {
                NormalizedPoint(
                    x: ($0.x - bounds.min.x) / max(0.001, bounds.width),
                    y: ($0.y - bounds.min.y) / max(0.001, bounds.height)
                )
            }
            let confidence = max(0.35, min(0.99, 0.58 + depthQuality * 0.4))
            pieces.append(
                RecognizedSeaGlass(
                    label: "바다유리 \(pieces.count + 1)",
                    size: MillimeterSize(width: bounds.width, height: bounds.height),
                    outline: normalized,
                    confidence: confidence,
                    color: colors[pieces.count % colors.count]
                )
            )
            if pieces.count >= maximumPieceCount { break }
        }

        pieces.sort { ($0.size.width * $0.size.height) > ($1.size.width * $1.size.height) }
        for index in pieces.indices { pieces[index].label = "바다유리 \(index + 1)" }
        guard !pieces.isEmpty else { throw ExperienceServiceError.noContours }

        return RecognitionDraft(
            pieces: pieces,
            measuredArea: MillimeterSize(width: 240, height: 180),
            capturedAt: Date(),
            sourceDescription: "목표 \(expectedPieceCount)개 · LiDAR 평면 투영 · 깊이 품질 \(Int((depthQuality * 100).rounded()))% · RGB 윤곽"
        )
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
