import ARKit
import AVFoundation
import Combine
import CoreImage
import Foundation
import ImageIO
import SceneKit
import simd
import SwiftUI
import Vision

enum ScanMotionCue: Hashable {
    case settle
    case raise
    case lower
    case level
    case hold

    var instruction: String {
        switch self {
        case .settle:
            "조각을 중앙에 두고 iPad를 움직이지 않은 채 책상과 평행하게 유지해 주세요"
        case .raise:
            "너무 가깝습니다. iPad를 책상에서 30 cm 이상 올려 주세요"
        case .lower:
            "너무 멉니다. iPad를 책상에서 90 cm 이내로 내려 주세요"
        case .level:
            "기울기가 큽니다. iPad 화면을 책상과 거의 평행하게 맞춰 주세요"
        case .hold:
            "좋습니다. 같은 위치와 각도를 그대로 유지해 주세요"
        }
    }
}

/// Value-only plane estimate that can safely cross from the background depth
/// estimator back to the main-actor service.
private struct DeskPlane {
    let transform: simd_float4x4
    let source: String
}

@MainActor
final class ARKitCaptureService: NSObject, ObservableObject, ExperienceCaptureService {
    let sourceName = "RGB AI 윤곽 · LiDAR 정지 연속 실측"
    let isDemo = false
    let session = ARSession()

    @Published private(set) var scanProgress = 0.0
    @Published private(set) var acceptedViewCount = 0
    @Published private(set) var scanGuidance = "버튼을 누른 뒤 iPad를 움직이지 말고 잠시 고정해 주세요"
    @Published private(set) var scanMotionCue: ScanMotionCue = .settle
    @Published private(set) var isAnalyzingScan = false

    var viewportSize = CGSize(width: 1_024, height: 768)
    private var hasStarted = false
    private var scanGeneration = 0
    private var activeConfiguration: ARWorldTrackingConfiguration?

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
            // Apple's depth samples request both products. Raw scene depth keeps
            // the current-frame geometry while smoothed depth fills sparse LiDAR
            // returns and damps reflective-table noise across neighboring frames.
            configuration.frameSemantics.insert(.sceneDepth)
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
                configuration.frameSemantics.insert(.smoothedSceneDepth)
            }
            configuration.environmentTexturing = .none
            activeConfiguration = configuration
            session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
            hasStarted = true
        } else if session.currentFrame == nil, let activeConfiguration {
            // A preview can survive a temporary camera interruption while the
            // ARSession itself stops producing frames. Re-running the same
            // configuration without reset preserves world tracking and avoids
            // forcing the visitor to leave the capture screen.
            session.run(activeConfiguration, options: [])
        }

        // Match Measure's scan-first workflow: do not call the session ready just
        // because one RGB frame exists. Give VIO and LiDAR time to agree on gravity,
        // camera intrinsics and at least one synchronized depth product.
        var hasSynchronizedDepth = false
        for _ in 0..<30 {
            if let frame = session.currentFrame,
               case .normal = frame.camera.trackingState,
               frame.sceneDepth != nil || frame.smoothedSceneDepth != nil {
                hasSynchronizedDepth = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard session.currentFrame != nil else { throw ExperienceServiceError.captureUnavailable }
        guard hasSynchronizedDepth else { throw ExperienceServiceError.trackingNotReady }
    }

    func capture(configuration _: ExperienceConfiguration) async throws -> RecognitionDraft {
        try await prepare()
        do {
            let successful = try await captureReadyAnalyses()
            scanProgress = 0.97
            scanMotionCue = .hold
            scanGuidance = "촬영 완료 · 정지 연속 프레임의 윤곽과 LiDAR 치수를 합치는 중입니다"
            isAnalyzingScan = true
            let draft = try await Task.detached(priority: .userInitiated) {
                // A transparent edge may disappear in an individual frame. Piece tracks
                // are therefore built from the stationary burst in one desk coordinate
                // system instead of requiring every frame to report the same count.
                guard successful.count >= 8,
                      let best = successful.max(by: { lhs, rhs in
                    lhs.selectionScore() < rhs.selectionScore()
                }) else {
                    throw ExperienceServiceError.noContours
                }
                let stabilized = best.stabilizedDraft(using: successful)
                guard !stabilized.pieces.isEmpty else {
                    throw ExperienceServiceError.noContours
                }
                guard best.hasStableDimensions(
                    using: successful,
                    stabilizedPieceCount: stabilized.pieces.count
                ) else {
                    throw ExperienceServiceError.noStablePlane
                }
                return stabilized
            }.value
            scanProgress = 1
            scanGuidance = "고정된 여러 프레임의 RGB 윤곽과 LiDAR 축척을 합쳤습니다"
            isAnalyzingScan = false
            pause(preserveCompletedState: true)
            return draft
        } catch {
            resetAfterInterruptedScan()
            throw error
        }
    }

    /// Builds one metric desk coordinate system, then samples a stationary burst.
    /// RGB supplies the high-resolution contour while LiDAR supplies the plane,
    /// metric scale and reliable top-surface offsets. Each ARFrame is analyzed
    /// immediately and released so the camera/depth buffer pool cannot stall.
    private func captureReadyAnalyses() async throws -> [VisionSeaGlassAnalyzer.Analysis] {
        var analyses: [VisionSeaGlassAnalyzer.Analysis] = []
        let generation = beginScanGeneration()
        defer { isAnalyzingScan = false }

        scanProgress = 0
        acceptedViewCount = 0
        isAnalyzingScan = false
        scanGuidance = "1단계 · iPad를 움직이지 마세요. 책상 평면을 여러 깊이 프레임으로 보정합니다"
        scanMotionCue = .settle

        let calibrationDeadline = Date().addingTimeInterval(12)
        let calibrationSampleTarget = 9
        var planeSamples: [DeskPlane] = []
        var previousPose: simd_float4x4?
        var referencePose: simd_float4x4?
        var lastFrameTimestamp = -Double.greatestFiniteMagnitude
        var lastFreshFrameAt = Date()
        var recoveryAttempts = 0

        while Date() < calibrationDeadline {
            try ensureScanIsActive(generation)
            guard let frame = session.currentFrame,
                  case .normal = frame.camera.trackingState,
                  frame.sceneDepth != nil || frame.smoothedSceneDepth != nil else {
                scanGuidance = "카메라와 LiDAR가 준비되는 중입니다. iPad를 그대로 고정해 주세요"
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }

            guard frame.timestamp > lastFrameTimestamp + 0.000_001 else {
                if Date().timeIntervalSince(lastFreshFrameAt) > 3,
                   recoveryAttempts < 2 {
                    recoveryAttempts += 1
                    resumeSessionWithoutReset()
                    lastFrameTimestamp = -Double.greatestFiniteMagnitude
                    lastFreshFrameAt = Date()
                }
                try await Task.sleep(nanoseconds: 70_000_000)
                continue
            }
            lastFrameTimestamp = frame.timestamp
            lastFreshFrameAt = Date()

            let pose = frame.camera.transform
            let isStill = previousPose.map { Self.isPoseStill(pose, comparedWith: $0) } ?? false
            previousPose = pose
            guard isStill else {
                planeSamples.removeAll(keepingCapacity: true)
                referencePose = nil
                scanProgress = 0
                acceptedViewCount = 0
                scanMotionCue = .settle
                scanGuidance = "iPad 움직임이 감지되었습니다. 한 위치에서 약 1초간 고정해 주세요"
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }

            guard let plane = await estimateDeskPlane(for: frame) else {
                scanGuidance = "책상 깊이를 확인하는 중입니다. 같은 위치를 유지해 주세요"
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }
            if let correction = Self.poseCorrection(frame: frame, plane: plane.transform) {
                planeSamples.removeAll(keepingCapacity: true)
                referencePose = nil
                scanMotionCue = correction
                scanGuidance = correction.instruction
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }

            if let first = planeSamples.first,
               !Self.areCompatibleDeskPlanes(plane.transform, first.transform) {
                planeSamples.removeAll(keepingCapacity: true)
            }
            planeSamples.append(plane)
            referencePose = pose
            scanMotionCue = .hold
            acceptedViewCount = min(2, Int(ceil(Double(planeSamples.count) / Double(calibrationSampleTarget) * 2)))
            scanProgress = min(0.20, Double(planeSamples.count) / Double(calibrationSampleTarget) * 0.20)
            scanGuidance = "책상 평면 보정 중 · iPad를 움직이지 마세요 (\(planeSamples.count)/\(calibrationSampleTarget))"
            if planeSamples.count >= calibrationSampleTarget {
                break
            }
            try await Task.sleep(nanoseconds: 75_000_000)
        }

        guard let referencePose,
              let referencePlane = Self.consensusDeskPlane(planeSamples) else {
            throw ExperienceServiceError.noStablePlane
        }

        let orientation = Self.interfaceOrientation
        let viewport = viewportSize
        let analysisTarget = 12
        let minimumAnalysisCount = 8
        let analysisDeadline = Date().addingTimeInterval(16)
        var lastAnalyzedTimestamp = -Double.greatestFiniteMagnitude
        var previousAnalysisPose: simd_float4x4?
        lastFrameTimestamp = -Double.greatestFiniteMagnitude
        lastFreshFrameAt = Date()
        recoveryAttempts = 0

        scanMotionCue = .hold
        scanGuidance = "2단계 · 위치를 그대로 유지하세요. RGB 윤곽과 LiDAR 치수를 반복 측정합니다"

        while Date() < analysisDeadline, analyses.count < analysisTarget {
            try ensureScanIsActive(generation)
            guard let frame = session.currentFrame,
                  case .normal = frame.camera.trackingState,
                  frame.sceneDepth != nil || frame.smoothedSceneDepth != nil else {
                scanGuidance = "동기화된 RGB·LiDAR 프레임을 기다리는 중입니다. iPad를 고정해 주세요"
                try await Task.sleep(nanoseconds: 80_000_000)
                continue
            }

            guard frame.timestamp > lastFrameTimestamp + 0.000_001 else {
                let staleDuration = Date().timeIntervalSince(lastFreshFrameAt)
                if staleDuration > 3, recoveryAttempts < 2 {
                    recoveryAttempts += 1
                    scanGuidance = "카메라 연결을 복구하고 있습니다. iPad를 움직이지 마세요"
                    resumeSessionWithoutReset()
                    lastFrameTimestamp = -Double.greatestFiniteMagnitude
                    lastFreshFrameAt = Date()
                } else if staleDuration > 10 {
                    throw ExperienceServiceError.scanInterrupted
                }
                try await Task.sleep(nanoseconds: 70_000_000)
                continue
            }
            lastFrameTimestamp = frame.timestamp
            lastFreshFrameAt = Date()

            guard frame.timestamp >= lastAnalyzedTimestamp + 0.14 else {
                try await Task.sleep(nanoseconds: 55_000_000)
                continue
            }

            let pose = frame.camera.transform
            let isStill = previousAnalysisPose.map {
                Self.isPoseStill(pose, comparedWith: $0)
            } ?? Self.isPoseNearReference(pose, reference: referencePose)
            previousAnalysisPose = pose
            guard isStill, Self.isPoseNearReference(pose, reference: referencePose) else {
                scanMotionCue = .settle
                scanGuidance = "iPad가 움직였습니다. 처음 위치에서 책상과 평행하게 고정해 주세요"
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }

            if let correction = Self.poseCorrection(frame: frame, plane: referencePlane.transform) {
                scanMotionCue = correction
                scanGuidance = correction.instruction
                try await Task.sleep(nanoseconds: 90_000_000)
                continue
            }

            guard let currentPlane = await estimateDeskPlane(for: frame),
                  Self.areCompatibleDeskPlanes(currentPlane.transform, referencePlane.transform) else {
                scanGuidance = "책상 깊이를 다시 확인하는 중입니다. 위치와 각도를 유지해 주세요"
                try await Task.sleep(nanoseconds: 80_000_000)
                continue
            }

            lastAnalyzedTimestamp = frame.timestamp
            if let analysis = await analyzeAndRelease(
                frame: frame,
                plane: referencePlane,
                orientation: orientation,
                viewport: viewport
            ) {
                analyses.append(analysis)
                acceptedViewCount = min(
                    5,
                    Int(ceil(Double(analyses.count) / Double(analysisTarget) * 5))
                )
                scanProgress = 0.20 + min(
                    0.72,
                    Double(analyses.count) / Double(analysisTarget) * 0.72
                )
                scanMotionCue = .hold
                scanGuidance = "정지 연속 측정 중 · 위치를 유지해 주세요 (\(analyses.count)/\(analysisTarget))"
            } else {
                scanGuidance = "윤곽을 다시 확인하고 있습니다. 손을 치우고 iPad를 고정해 주세요"
            }
            try await Task.sleep(nanoseconds: 65_000_000)
        }

        if analyses.count >= minimumAnalysisCount {
            acceptedViewCount = 5
            scanMotionCue = .hold
            scanGuidance = "정지 프레임을 충분히 확보했습니다. 움직이지 말고 분석을 기다려 주세요"
            return analyses
        }
        guard let frame = session.currentFrame else {
            throw ExperienceServiceError.captureUnavailable
        }
        guard case .normal = frame.camera.trackingState else {
            throw ExperienceServiceError.trackingNotReady
        }
        throw ExperienceServiceError.noStablePlane
    }

    private func estimateDeskPlane(for frame: ARFrame) async -> DeskPlane? {
        await Task.detached(priority: .userInitiated) {
            Self.deskPlane(in: frame)
        }.value
    }

    private func analyzeAndRelease(
        frame: ARFrame,
        plane: DeskPlane,
        orientation: UIInterfaceOrientation,
        viewport: CGSize
    ) async -> VisionSeaGlassAnalyzer.Analysis? {
        await Task.detached(priority: .userInitiated) {
            // Prefer the synchronized raw depth for metric validation. Temporal
            // smoothing is the fallback; the burst performs its own robust fusion.
            let quality = (frame.sceneDepth ?? frame.smoothedSceneDepth)
                .map(DepthQualityEvaluator.evaluate) ?? 0
            return try? VisionSeaGlassAnalyzer().analyze(
                frame: frame,
                planeTransform: plane.transform,
                interfaceOrientation: orientation,
                viewportSize: viewport,
                depthQuality: quality,
                maximumPieceCount: 20,
                planeSource: plane.source
            )
        }.value
    }

    private static func isPoseNearReference(
        _ current: simd_float4x4,
        reference: simd_float4x4
    ) -> Bool {
        let currentPosition = SIMD3<Float>(current.columns.3.x, current.columns.3.y, current.columns.3.z)
        let referencePosition = SIMD3<Float>(reference.columns.3.x, reference.columns.3.y, reference.columns.3.z)
        let translation = simd_distance(currentPosition, referencePosition)
        let currentForward = simd_normalize(-SIMD3<Float>(current.columns.2.x, current.columns.2.y, current.columns.2.z))
        let referenceForward = simd_normalize(-SIMD3<Float>(reference.columns.2.x, reference.columns.2.y, reference.columns.2.z))
        return translation <= 0.018 && simd_dot(currentForward, referenceForward) >= 0.9986
    }

    private static func areCompatibleDeskPlanes(
        _ candidate: simd_float4x4,
        _ reference: simd_float4x4
    ) -> Bool {
        let candidateOrigin = SIMD3<Float>(
            candidate.columns.3.x,
            candidate.columns.3.y,
            candidate.columns.3.z
        )
        let referenceOrigin = SIMD3<Float>(
            reference.columns.3.x,
            reference.columns.3.y,
            reference.columns.3.z
        )
        let candidateNormal = simd_normalize(SIMD3<Float>(
            candidate.columns.1.x,
            candidate.columns.1.y,
            candidate.columns.1.z
        ))
        let referenceNormal = simd_normalize(SIMD3<Float>(
            reference.columns.1.x,
            reference.columns.1.y,
            reference.columns.1.z
        ))
        let normalAgreement = abs(simd_dot(candidateNormal, referenceNormal))
        let signedOffset = abs(simd_dot(candidateOrigin - referenceOrigin, referenceNormal))
        return normalAgreement >= 0.9975 && signedOffset <= 0.006
    }

    private static func isPoseStill(
        _ current: simd_float4x4,
        comparedWith previous: simd_float4x4
    ) -> Bool {
        let currentPosition = SIMD3<Float>(current.columns.3.x, current.columns.3.y, current.columns.3.z)
        let previousPosition = SIMD3<Float>(previous.columns.3.x, previous.columns.3.y, previous.columns.3.z)
        let translation = simd_distance(currentPosition, previousPosition)
        let currentForward = simd_normalize(-SIMD3<Float>(current.columns.2.x, current.columns.2.y, current.columns.2.z))
        let previousForward = simd_normalize(-SIMD3<Float>(previous.columns.2.x, previous.columns.2.y, previous.columns.2.z))
        let directionAgreement = simd_dot(currentForward, previousForward)
        return translation <= 0.0045 && directionAgreement >= 0.9996
    }

    private func beginScanGeneration() -> Int {
        scanGeneration += 1
        return scanGeneration
    }

    private func ensureScanIsActive(_ generation: Int) throws {
        try Task.checkCancellation()
        guard generation == scanGeneration, hasStarted else {
            throw CancellationError()
        }
    }

    /// Requests fresh frames without resetting the world origin or discarding
    /// the desk-plane coordinate system already used by accepted observations.
    /// This is intentionally non-destructive: a brief iOS camera interruption
    /// should not erase scan progress or create a different metric frame.
    private func resumeSessionWithoutReset() {
        guard hasStarted, let activeConfiguration else { return }
        session.run(activeConfiguration, options: [])
    }

    /// Locks the burst to one robust metric desk plane. Nine independent raw /
    /// smoothed LiDAR estimates are reduced to a median height before any glass
    /// dimensions are calculated, preventing a single reflective-depth outlier
    /// from scaling every contour incorrectly.
    private static func consensusDeskPlane(_ samples: [DeskPlane]) -> DeskPlane? {
        let heights = samples.map { $0.transform.columns.3.y }.sorted()
        guard heights.count >= 5 else { return nil }
        let medianHeight = heights[heights.count / 2]
        let deviations = heights.map { abs($0 - medianHeight) }.sorted()
        let mad = deviations[deviations.count / 2]
        let heightTolerance = min(0.008, max(0.003, mad * 3.0))
        let heightInliers = samples.filter {
            abs($0.transform.columns.3.y - medianHeight) <= heightTolerance
        }
        guard heightInliers.count >= 5 else { return nil }
        let stableHeights = heightInliers.map { $0.transform.columns.3.y }.sorted()
        let consensusHeight = stableHeights[stableHeights.count / 2]
        let reference = heightInliers.min {
            abs($0.transform.columns.3.y - consensusHeight)
                < abs($1.transform.columns.3.y - consensusHeight)
        }!
        var consensusTransform = reference.transform
        var consensusOrigin = consensusTransform.columns.3
        consensusOrigin.y = consensusHeight
        consensusTransform.columns.3 = consensusOrigin
        return DeskPlane(
            transform: consensusTransform,
            source: reference.source + " · 9프레임 기준면 합의"
        )
    }

    nonisolated private static func deskPlane(in frame: ARFrame) -> DeskPlane? {
        let rawTransform = frame.sceneDepth.flatMap {
            DepthDeskPlaneEstimator.estimate(frame: frame, depth: $0)
        }
        let smoothedTransform = frame.smoothedSceneDepth.flatMap {
            DepthDeskPlaneEstimator.estimate(frame: frame, depth: $0)
        }
        let anchorTransform = bestDeskPlane(in: frame)?.transform

        // Scene depth is synchronized with the RGB frame and therefore owns the
        // metric scale. An ARPlaneAnchor is allowed to damp noise only when it
        // already agrees closely; it must never pull a thin object measurement
        // toward an unrelated floor/seed plane.
        guard rawTransform != nil || smoothedTransform != nil || anchorTransform != nil else {
            return nil
        }
        let depthTransforms = [rawTransform, smoothedTransform].compactMap { $0 }
        let depthHeight: Float?
        if depthTransforms.count == 2 {
            let rawHeight = depthTransforms[0].columns.3.y
            let smoothHeight = depthTransforms[1].columns.3.y
            depthHeight = abs(rawHeight - smoothHeight) <= 0.012
                ? (rawHeight + smoothHeight) / 2
                : rawTransform?.columns.3.y
        } else {
            depthHeight = depthTransforms.first?.columns.3.y
        }

        var fusedHeight = depthHeight ?? anchorTransform!.columns.3.y
        if let depthHeight, let anchorHeight = anchorTransform?.columns.3.y,
           abs(depthHeight - anchorHeight) <= 0.010 {
            fusedHeight = depthHeight * 0.80 + anchorHeight * 0.20
        }
        var transform = rawTransform ?? smoothedTransform ?? anchorTransform!
        var origin = transform.columns.3
        origin.y = fusedHeight
        transform.columns.3 = origin
        let source: String
        if rawTransform != nil, smoothedTransform != nil, anchorTransform != nil {
            source = "ARKit·LiDAR 3중 평면"
        } else if rawTransform != nil, smoothedTransform != nil {
            source = "LiDAR 원시·평활 융합"
        } else if anchorTransform != nil, (rawTransform != nil || smoothedTransform != nil) {
            source = "ARKit·LiDAR 융합"
        } else if anchorTransform != nil {
            source = "ARKit 추적 평면"
        } else {
            source = "LiDAR 동기 평면"
        }
        return DeskPlane(transform: transform, source: source)
    }

    /// The device may tilt moderately during the scan, but every piece must stay
    /// visible and the ray must still meet the desk at a useful angle.
    /// Returns a concrete correction instead of leaving visitors to guess which
    /// angle or height prevented a keyframe from being accepted.
    private static func poseCorrection(
        frame: ARFrame,
        plane: simd_float4x4
    ) -> ScanMotionCue? {
        let camera = frame.camera.transform
        let cameraHeight = camera.columns.3.y - plane.columns.3.y
        let forward = simd_normalize(-SIMD3<Float>(
            camera.columns.2.x,
            camera.columns.2.y,
            camera.columns.2.z
        ))
        let downwardAlignment = simd_dot(forward, SIMD3<Float>(0, -1, 0))
        if cameraHeight < 0.30 {
            return .raise
        }
        if cameraHeight > 0.90 {
            return .lower
        }
        if downwardAlignment < 0.91 {
            return .level
        }
        return nil
    }

    nonisolated private static func bestDeskPlane(in frame: ARFrame) -> ARPlaneAnchor? {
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
            // Early in the scan ARKit may expose only a small seed extent.
            // Its metric transform is already useful; do not wait for a large
            // rectangle before allowing it to stabilize sparse LiDAR depth.
            return area >= 0.006 && distance >= 0.16 && distance <= 1.8
        }

        return planes.max { lhs, rhs in
            deskPlaneScore(lhs, cameraPosition: cameraPosition)
                < deskPlaneScore(rhs, cameraPosition: cameraPosition)
        }
    }

    nonisolated private static func deskPlaneScore(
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

    func pause(preserveCompletedState: Bool = false) {
        scanGeneration += 1
        session.pause()
        hasStarted = false
        isAnalyzingScan = false
        if !preserveCompletedState {
            scanProgress = 0
            acceptedViewCount = 0
            scanGuidance = "버튼을 누른 뒤 iPad를 움직이지 말고 잠시 고정해 주세요"
            scanMotionCue = .settle
        }
    }

    private func resetAfterInterruptedScan() {
        pause()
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

private enum DepthDeskPlaneEstimator {
    /// ARKit world space is gravity aligned, so a horizontal desk has an almost
    /// constant world-space Y value. The modal LiDAR height is robust to the
    /// smaller number of returns from objects sitting above that desk.
    static func estimate(frame: ARFrame, depth: ARDepthData) -> simd_float4x4? {
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else {
            return nil
        }

        CVPixelBufferLockBaseAddress(map, .readOnly)
        let confidenceMap = depth.confidenceMap
        if let confidenceMap {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
        }
        defer {
            if let confidenceMap {
                CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
            }
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
        }

        guard let depthBase = CVPixelBufferGetBaseAddress(map) else { return nil }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let depthStride = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float32>.stride
        let depthPixels = depthBase.assumingMemoryBound(to: Float32.self)

        // ARCamera intrinsics are calibrated for imageResolution. Scale them to
        // the much smaller scene-depth grid exactly once before unprojection.
        let calibrationWidth = max(1, Float(frame.camera.imageResolution.width))
        let calibrationHeight = max(1, Float(frame.camera.imageResolution.height))
        let scaleX = Float(width) / calibrationWidth
        let scaleY = Float(height) / calibrationHeight
        let intrinsics = frame.camera.intrinsics
        let fx = intrinsics.columns.0.x * scaleX
        let fy = intrinsics.columns.1.y * scaleY
        let cx = intrinsics.columns.2.x * scaleX
        let cy = intrinsics.columns.2.y * scaleY
        guard fx > 1, fy > 1 else { return nil }

        let confidenceBase = confidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let confidencePixels = confidenceBase?.assumingMemoryBound(to: UInt8.self)
        let confidenceStride = confidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        var allHeights: [Float] = []
        var trustedHeights: [Float] = []
        allHeights.reserveCapacity(2_000)
        trustedHeights.reserveCapacity(2_000)
        let xRange = (width / 10)..<(width * 9 / 10)
        let yRange = (height / 10)..<(height * 9 / 10)
        let step = max(2, min(width, height) / 70)

        for y in stride(from: yRange.lowerBound, to: yRange.upperBound, by: step) {
            for x in stride(from: xRange.lowerBound, to: xRange.upperBound, by: step) {
                let value = depthPixels[y * depthStride + x]
                guard value.isFinite, value >= 0.18, value <= 1.80 else { continue }

                let cameraPoint = SIMD4<Float>(
                    (Float(x) - cx) / fx * value,
                    -(Float(y) - cy) / fy * value,
                    -value,
                    1
                )
                let worldPoint = frame.camera.transform * cameraPoint
                allHeights.append(worldPoint.y)
                let hasTrustedConfidence = confidencePixels.map {
                    $0[y * confidenceStride + x] >= UInt8(ARConfidenceLevel.medium.rawValue)
                } ?? true
                if hasTrustedConfidence {
                    trustedHeights.append(worldPoint.y)
                }
            }
        }

        // Polished, white and transparent scenes frequently receive low LiDAR
        // confidence even though their depth samples are metrically useful. Use
        // medium/high samples when enough exist, otherwise fall back to every
        // finite sample and let robust consensus reject outliers.
        let heights = trustedHeights.count >= 35 ? trustedHeights : allHeights
        guard heights.count >= 24 else { return nil }
        let binWidth: Float = 0.004
        var bins: [Int: Int] = [:]
        for height in heights {
            bins[Int((height / binWidth).rounded()), default: 0] += 1
        }
        // The desk occupies the largest image region. Selecting the actual mode,
        // rather than the lowest merely-substantial bin, prevents a sparse bad
        // reflection below the desk from inflating every measured dimension.
        guard let modalBin = bins.max(by: { lhs, rhs in
            if lhs.value == rhs.value { return lhs.key > rhs.key }
            return lhs.value < rhs.value
        })?.key else { return nil }
        let modalHeight = Float(modalBin) * binWidth
        let inliers = heights.filter { abs($0 - modalHeight) <= 0.012 }
        guard inliers.count >= max(18, Int(Double(heights.count) * 0.12)) else { return nil }

        let sorted = inliers.sorted()
        let deskHeight = sorted[sorted.count / 2]
        let cameraPosition = frame.camera.transform.columns.3
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(cameraPosition.x, deskHeight, cameraPosition.z, 1)
        return transform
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

/// Kept temporarily as a conservative fallback implementation while the
/// sensor-fusion recognizer in SeaGlassVisionRecognizer.swift is validated.
private struct LegacyVisionSeaGlassAnalyzer {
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
            sourceDescription: "색유리 \(pieces.count)개 감지 · 책상 평면 실측 · LiDAR 품질 \(Int((depthQuality * 100).rounded()))% · RGB 다중 윤곽"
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
