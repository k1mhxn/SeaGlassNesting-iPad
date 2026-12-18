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
        /// Millimetre coordinates in one ARKit-tracked desk frame. Unlike image
        /// centres, these remain comparable across the stationary burst.
        let metricCenters: [Vec2]
        let metricPolygons: [Polygon2D]

        private struct Observation {
            let analysisIndex: Int
            let piece: RecognizedSeaGlass
            let polygon: Polygon2D
            let center: Vec2
        }

        private struct Track {
            var observations: [Observation]
            var center: Vec2
        }

        func selectionScore() -> Double {
            let count = draft.pieces.count
            // Count is learned from cross-frame consensus, not an operator
            // preset. Prefer frames with repeatable sensor-supported instances.
            return averageConfidence
                + Double(sensorSupportedCount) * 0.075
                + min(0.30, Double(count) * 0.025)
        }

        /// Builds physical piece tracks across all stationary frames. Dimensions use a
        /// robust median, while the outline comes from the observation with the
        /// smallest total boundary disagreement (the polygon medoid). This keeps
        /// real concavities without averaging a shadow into the glass.
        func stabilizedDraft(using analyses: [Analysis]) -> RecognitionDraft {
            let required = Self.minimumObservationCount(for: analyses.count)
            let tracks = Self.makeTracks(from: analyses)
                .filter { $0.observations.count >= required }
            var pieces: [RecognizedSeaGlass] = []

            for track in tracks {
                let rawWidths = track.observations.map { $0.piece.size.width }
                let rawHeights = track.observations.map { $0.piece.size.height }
                let medianWidth = Self.median(rawWidths)
                let medianHeight = Self.median(rawHeights)
                let observations = track.observations.filter {
                    // Color/refraction moves a detected boundary by a few RGB
                    // pixels between frames. Keep the robust central cluster and
                    // reject true outliers, rather than failing a valid physical
                    // piece because one edge moved slightly on a glossy desk.
                    abs($0.piece.size.width - medianWidth) <= max(1.2, medianWidth * 0.08)
                        && abs($0.piece.size.height - medianHeight) <= max(1.2, medianHeight * 0.08)
                }
                guard observations.count >= required,
                      let medoid = MultiViewContourFusion.medoid(
                          of: observations.map(\.polygon)
                      ),
                      let footprint = OrientedMetricFootprint(polygon: medoid) else {
                    continue
                }

                let widths = observations.map { $0.piece.size.width }
                let heights = observations.map { $0.piece.size.height }
                let observationRatio = min(
                    1,
                    Double(observations.count) / Double(max(1, analyses.count))
                )
                let dispersion = max(Self.relativeMAD(widths), Self.relativeMAD(heights))
                let repeatability = max(0, 1 - min(1, dispersion / 0.04))
                let shapeDistances = observations.map {
                    MultiViewContourFusion.symmetricBoundaryDistance($0.polygon, medoid)
                }
                let shapeAgreement = max(0, 1 - min(1, Self.median(shapeDistances) / 2.5))
                let sourcePiece = observations.max {
                    $0.piece.confidence < $1.piece.confidence
                }!.piece
                let stabilizedConfidence = min(
                    0.995,
                    0.70 + observationRatio * 0.15 + repeatability * 0.10 + shapeAgreement * 0.045
                )
                pieces.append(
                    RecognizedSeaGlass(
                        label: "바다유리",
                        size: MillimeterSize(
                            width: Self.median(widths),
                            height: Self.median(heights)
                        ),
                        outline: footprint.outline,
                        confidence: max(sourcePiece.confidence, stabilizedConfidence),
                        color: sourcePiece.color
                    )
                )
            }

            pieces.sort {
                $0.size.width * $0.size.height > $1.size.width * $1.size.height
            }
            for index in pieces.indices {
                pieces[index].label = "바다유리 \(index + 1)"
            }
            return RecognitionDraft(
                pieces: pieces,
                measuredArea: draft.measuredArea,
                capturedAt: draft.capturedAt,
                sourceDescription: draft.sourceDescription
                    + " · \(analyses.count)프레임 RGB 윤곽·LiDAR 공통좌표 합의"
            )
        }

        /// Rejects a burst when the same physical edge does not reproduce at
        /// nearly the same metric size. Returning a confident-looking number
        /// from a moving camera or a bad reflective-depth frame is worse than
        /// asking the visitor to hold the iPad still and capture again.
        func hasStableDimensions(
            using analyses: [Analysis],
            stabilizedPieceCount: Int,
            minimumObservations: Int = 5,
            maximumRelativeMAD: Double = 0.050
        ) -> Bool {
            guard analyses.count >= minimumObservations else { return false }
            let required = max(
                minimumObservations,
                Self.minimumObservationCount(for: analyses.count)
            )
            let tracks = Self.makeTracks(from: analyses)
                .filter { $0.observations.count >= required }
            guard !tracks.isEmpty, stabilizedPieceCount > 0 else { return false }

            let stableTrackCount = tracks.reduce(into: 0) { count, track in
                let widths = track.observations.map { $0.piece.size.width }
                let heights = track.observations.map { $0.piece.size.height }
                guard widths.count >= required,
                      Self.relativeMAD(widths) <= maximumRelativeMAD,
                      Self.relativeMAD(heights) <= maximumRelativeMAD,
                      let medoid = MultiViewContourFusion.medoid(
                          of: track.observations.map(\.polygon)
                      ) else {
                    return
                }
                let shapeDistances = track.observations.map {
                    MultiViewContourFusion.symmetricBoundaryDistance($0.polygon, medoid)
                }
                let shortSide = min(Self.median(widths), Self.median(heights))
                guard Self.median(shapeDistances) <= max(2.0, shortSide * 0.08) else {
                    return
                }
                count += 1
            }

            // Candidate counts fluctuate when a transparent edge disappears in
            // one view. The lower median estimates the recurring real pieces
            // without letting a single shadow/foreground-mask split raise the
            // requirement. Each returned piece must still have the independent
            // observations and metric repeatability checked above.
            let recurringPieceCount = Self.lowerMedian(
                analyses.map { $0.draft.pieces.count }.filter { $0 > 0 }
            )
            let requiredStablePieces = max(1, min(recurringPieceCount, stabilizedPieceCount))
            return stableTrackCount >= requiredStablePieces
        }

        private static func makeTracks(from analyses: [Analysis]) -> [Track] {
            let ordered = analyses.enumerated().sorted {
                $0.element.selectionScore() > $1.element.selectionScore()
            }
            var tracks: [Track] = []
            for (analysisIndex, analysis) in ordered {
                let count = min(
                    analysis.draft.pieces.count,
                    min(analysis.metricCenters.count, analysis.metricPolygons.count)
                )
                for index in 0..<count {
                    let observation = Observation(
                        analysisIndex: analysisIndex,
                        piece: analysis.draft.pieces[index],
                        polygon: analysis.metricPolygons[index],
                        center: analysis.metricCenters[index]
                    )
                    let eligible = tracks.indices.filter { trackIndex in
                        !tracks[trackIndex].observations.contains {
                            $0.analysisIndex == analysisIndex
                        }
                    }
                    let nearest = eligible.min {
                        tracks[$0].center.distance(to: observation.center)
                            < tracks[$1].center.distance(to: observation.center)
                    }
                    if let nearest,
                       tracks[nearest].center.distance(to: observation.center) <= 12.0 {
                        tracks[nearest].observations.append(observation)
                        let centers = tracks[nearest].observations.map(\.center)
                        tracks[nearest].center = centers.reduce(.zero, +) / Double(centers.count)
                    } else {
                        tracks.append(Track(observations: [observation], center: observation.center))
                    }
                }
            }
            return tracks
        }

        private static func minimumObservationCount(for analysisCount: Int) -> Int {
            // A real stationary piece must recur in a majority of synchronized
            // frames. This removes one-frame reflections, shadows and split masks
            // without requiring a transparent edge to appear in every frame.
            max(5, Int(ceil(Double(analysisCount) * 0.55)))
        }

        private static func lowerMedian(_ values: [Int]) -> Int {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            return sorted[(sorted.count - 1) / 2]
        }

        private static func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            if sorted.count.isMultiple(of: 2) {
                return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            }
            return sorted[sorted.count / 2]
        }

        private static func relativeMAD(_ values: [Double]) -> Double {
            let center = median(values)
            guard center > 0 else { return .infinity }
            return median(values.map { abs($0 - center) }) / center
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

        /// LiDAR establishes the metric desk plane and confirms object height;
        /// the full-resolution colored boundary defines the final silhouette.
        /// Scene depth is much lower resolution than RGB and must not enlarge a
        /// thin edge through depth-grid dilation.
        var geometryPriority: Int {
            switch self {
            case .coloredGlass: 4
            case .lidarHeight: 3
            case .aiForeground: 2
            case .refractedEdge: 1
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

        var hasColoredBoundary: Bool {
            sources.contains(.coloredGlass)
        }

        var hasIndependentPhysicalSupport: Bool {
            sources.contains(.aiForeground) && sources.contains(.lidarHeight)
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
        // Current-frame raw depth is synchronized with the RGB contour. Use the
        // smoothed product only when raw depth is absent; stationary burst fusion
        // provides temporal denoising without blurring an edge across motion.
        let depth = frame.sceneDepth ?? frame.smoothedSceneDepth
        let depthProjection = depth.flatMap {
            DepthMetricProjection(frame: frame, depth: $0, planeTransform: planeTransform)
        }

        var candidates: [Candidate] = []

        // Apple Vision's on-device class-agnostic AI supplies one mask per
        // noticeable foreground instance. No image leaves the iPad.
        if let groups = try? foregroundInstanceContours(in: sourceImage) {
            for group in groups {
                appendCandidates(
                    from: group,
                    source: .aiForeground,
                    projection: projection,
                    depthProjection: depthProjection,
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
                depthProjection: depthProjection,
                into: &candidates
            )
        }

        // Opaque and many translucent pieces produce a reliable positive height
        // above the desk. Transparent pieces may not, so this is supporting
        // evidence rather than a mandatory condition.
        if let depth,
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
                depthProjection: depthProjection,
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
                depthProjection: depthProjection,
                into: &candidates
            )
        }

        let selected = selectCandidates(
            candidates,
            maximumPieceCount: maximumPieceCount
        )
        guard !selected.isEmpty else { throw ExperienceServiceError.noContours }

        let colors = SeaGlassColorToken.allCases
        var piecesWithConfidence: [(
            piece: RecognizedSeaGlass,
            confidence: Double,
            area: Double,
            metricCenter: Vec2,
            metricPolygon: Polygon2D
        )] = []
        for (index, candidate) in selected.enumerated() {
            // A screen-aligned bounding box inflates every rotated piece (a
            // 50 x 15 mm strip can look almost square). Canonicalize the real
            // metric polygon with its minimum-area oriented rectangle first.
            guard let footprint = OrientedMetricFootprint(polygon: candidate.polygon) else {
                continue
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
                        size: footprint.size,
                        outline: footprint.outline,
                        confidence: confidence,
                        color: colors[index % colors.count]
                    ),
                    confidence,
                    footprint.area,
                    candidate.polygon.centroid,
                    candidate.polygon
                )
            )
        }

        guard !piecesWithConfidence.isEmpty else {
            throw ExperienceServiceError.noContours
        }

        piecesWithConfidence.sort { $0.area > $1.area }
        for index in piecesWithConfidence.indices {
            piecesWithConfidence[index].piece.label = "바다유리 \(index + 1)"
        }
        let pieces = piecesWithConfidence.map { $0.piece }
        let metricCenters = piecesWithConfidence.map { $0.metricCenter }
        let metricPolygons = piecesWithConfidence.map { $0.metricPolygon }
        let averageConfidence = piecesWithConfidence.map { $0.confidence }.reduce(0, +)
            / Double(max(1, piecesWithConfidence.count))
        let aiCount = selected.filter { $0.sources.contains(.aiForeground) }.count
        let sensorSupportedCount = selected.filter(\.isSensorSupported).count

        return Analysis(
            draft: RecognitionDraft(
                pieces: pieces,
                measuredArea: projection.measuredArea,
                capturedAt: Date(),
                sourceDescription: "색유리 \(pieces.count)개 감지 · 온디바이스 AI \(aiCount)개 · \(planeSource) 실측 · LiDAR 품질 \(Int((depthQuality * 100).rounded()))% · 다중 프레임 센서융합"
            ),
            averageConfidence: averageConfidence,
            sensorSupportedCount: sensorSupportedCount,
            metricCenters: metricCenters,
            metricPolygons: metricPolygons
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
        request.maximumImageDimension = max(
            CVPixelBufferGetWidth(mask),
            CVPixelBufferGetHeight(mask)
        )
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
        request.maximumImageDimension = max(
            1_024,
            Int(max(image.extent.width, image.extent.height).rounded())
        )
        request.regionOfInterest = CGRect(x: 0.055, y: 0.055, width: 0.89, height: 0.89)
        let handler = VNImageRequestHandler(ciImage: edgeImage, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results?.first?.topLevelContours ?? []
    }

    private func appendCandidates(
        from contours: [VNContour],
        source: CandidateSource,
        projection: MetricProjection,
        depthProjection: DepthMetricProjection?,
        into candidates: inout [Candidate]
    ) {
        for contour in contours {
            guard contour.pointCount >= 4,
                  let approximation = try? contour.polygonApproximation(epsilon: 0.0018) else {
                continue
            }
            let visionPoints = approximation.normalizedPath.recognitionPoints
            guard visionPoints.count >= 3, visionPoints.count <= 96 else { continue }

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
                  imageCenter.y <= 0.925 else {
                continue
            }

            let objectHeight = depthProjection?.medianObjectHeight(in: imageBounds)
            guard let metricPolygon = projection.metricPolygon(
                for: visionPoints,
                planeOffsetMeters: objectHeight ?? 0
            ),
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
        let currentGeometryPriority = current.sources.map(\.geometryPriority).max() ?? 0
        let candidateGeometryPriority = candidate.sources.map(\.geometryPriority).max() ?? 0
        let preferred: Candidate
        if candidateGeometryPriority != currentGeometryPriority {
            preferred = candidateGeometryPriority > currentGeometryPriority ? candidate : current
        } else {
            preferred = candidate.score > current.score ? candidate : current
        }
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
        let pool = candidates.filter {
            !$0.isEdgeOnly && ($0.hasColoredBoundary || $0.hasIndependentPhysicalSupport)
        }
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

/// Compares contours after every RGB observation has been projected into the
/// same ARKit-tracked desk coordinate system. A medoid is deliberately used
/// instead of averaging vertices: different views rarely have the same vertex
/// count, and a numerical average can erase a real concavity or blend a shadow
/// into the glass edge.
enum MultiViewContourFusion {
    static func medoid(of polygons: [Polygon2D]) -> Polygon2D? {
        guard !polygons.isEmpty else { return nil }
        guard polygons.count > 1 else { return polygons[0] }

        let bestIndex = polygons.indices.min { lhs, rhs in
            totalBoundaryDistance(from: polygons[lhs], in: polygons)
                < totalBoundaryDistance(from: polygons[rhs], in: polygons)
        }
        return bestIndex.map { polygons[$0] }
    }

    /// A robust symmetric contour distance in millimetres. The 80th percentile
    /// catches a missing corner while ignoring a handful of Vision vertices
    /// disturbed by glare at one edge.
    static func symmetricBoundaryDistance(
        _ lhs: Polygon2D,
        _ rhs: Polygon2D
    ) -> Double {
        max(
            directedBoundaryDistance(from: lhs, to: rhs),
            directedBoundaryDistance(from: rhs, to: lhs)
        )
    }

    private static func totalBoundaryDistance(
        from polygon: Polygon2D,
        in polygons: [Polygon2D]
    ) -> Double {
        polygons.reduce(0) { partial, candidate in
            partial + symmetricBoundaryDistance(polygon, candidate)
        }
    }

    private static func directedBoundaryDistance(
        from source: Polygon2D,
        to target: Polygon2D
    ) -> Double {
        guard !source.vertices.isEmpty, !target.edges.isEmpty else {
            return .infinity
        }
        let distances = source.vertices.map { point in
            target.edges.map { edge in
                PolygonGeometry.distance(from: point, to: edge)
            }.min() ?? .infinity
        }.sorted()
        let percentileIndex = Int(
            floor(Double(max(0, distances.count - 1)) * 0.80)
        )
        return distances[percentileIndex]
    }
}

/// Expresses an arbitrary detected polygon in its own long/short-axis frame.
/// This keeps the full concave outline used by NFP while reporting physical
/// dimensions that do not change when the piece is rotated on the desk.
private struct OrientedMetricFootprint {
    let size: MillimeterSize
    let outline: [NormalizedPoint]
    let area: Double

    init?(polygon: Polygon2D) {
        let vertices = polygon.vertices
        guard vertices.count >= 3 else { return nil }

        struct Orientation {
            let angle: Double
            let minX: Double
            let maxX: Double
            let minY: Double
            let maxY: Double

            var width: Double { maxX - minX }
            var height: Double { maxY - minY }
            var area: Double { width * height }
        }

        var best: Orientation?
        for index in vertices.indices {
            let next = vertices[(index + 1) % vertices.count]
            let current = vertices[index]
            let dx = next.x - current.x
            let dy = next.y - current.y
            guard hypot(dx, dy) > 0.25 else { continue }
            let angle = atan2(dy, dx)
            let cosine = cos(angle)
            let sine = sin(angle)
            let rotated = vertices.map { point in
                Vec2(
                    x: point.x * cosine + point.y * sine,
                    y: -point.x * sine + point.y * cosine
                )
            }
            let bounds = BoundingBox2D(points: rotated)
            let orientation = Orientation(
                angle: angle,
                minX: bounds.min.x,
                maxX: bounds.max.x,
                minY: bounds.min.y,
                maxY: bounds.max.y
            )
            if best == nil || orientation.area < best!.area {
                best = orientation
            }
        }

        guard let best, best.width >= 3, best.height >= 3 else { return nil }
        let cosine = cos(best.angle)
        let sine = sin(best.angle)
        let rotated = vertices.map { point in
            Vec2(
                x: point.x * cosine + point.y * sine,
                y: -point.x * sine + point.y * cosine
            )
        }

        let longSideIsX = best.width >= best.height
        let width = longSideIsX ? best.width : best.height
        let height = longSideIsX ? best.height : best.width
        let normalized = rotated.map { point -> NormalizedPoint in
            if longSideIsX {
                return NormalizedPoint(
                    x: (point.x - best.minX) / max(0.001, width),
                    y: (point.y - best.minY) / max(0.001, height)
                )
            }
            // Rotate another 90 degrees so width is always the physical long
            // axis. Rotation preserves the original polygon topology.
            return NormalizedPoint(
                x: (point.y - best.minY) / max(0.001, width),
                y: (best.maxX - point.x) / max(0.001, height)
            )
        }

        guard normalized.allSatisfy({ point in
            point.x.isFinite && point.y.isFinite
                && point.x >= -0.01 && point.x <= 1.01
                && point.y >= -0.01 && point.y <= 1.01
        }) else { return nil }

        self.size = MillimeterSize(width: width, height: height)
        self.outline = normalized
        self.area = polygon.area
    }
}

private struct MetricProjection {
    let cameraTransform: simd_float4x4
    let imageWidth: Double
    let imageHeight: Double
    let fx: Double
    let fy: Double
    let cx: Double
    let cy: Double
    let planeOrigin: SIMD3<Float>
    let planeNormal: SIMD3<Float>
    let planeXAxis: SIMD3<Float>
    let planeYAxis: SIMD3<Float>

    init(
        frame: ARFrame,
        planeTransform: simd_float4x4,
        interfaceOrientation _: UIInterfaceOrientation,
        viewportSize _: CGSize
    ) throws {
        let bufferWidth = Double(CVPixelBufferGetWidth(frame.capturedImage))
        let bufferHeight = Double(CVPixelBufferGetHeight(frame.capturedImage))
        let calibrationWidth = max(1, Double(frame.camera.imageResolution.width))
        let calibrationHeight = max(1, Double(frame.camera.imageResolution.height))
        let scaleX = bufferWidth / calibrationWidth
        let scaleY = bufferHeight / calibrationHeight
        let intrinsics = frame.camera.intrinsics

        let normal = SIMD3<Float>(
            planeTransform.columns.1.x,
            planeTransform.columns.1.y,
            planeTransform.columns.1.z
        )
        let xAxis = SIMD3<Float>(
            planeTransform.columns.0.x,
            planeTransform.columns.0.y,
            planeTransform.columns.0.z
        )
        let yAxis = SIMD3<Float>(
            planeTransform.columns.2.x,
            planeTransform.columns.2.y,
            planeTransform.columns.2.z
        )
        guard bufferWidth > 1, bufferHeight > 1,
              intrinsics.columns.0.x > 1, intrinsics.columns.1.y > 1,
              simd_length_squared(normal) > 0.9,
              simd_length_squared(xAxis) > 0.9,
              simd_length_squared(yAxis) > 0.9 else {
            throw ExperienceServiceError.noStablePlane
        }

        self.cameraTransform = frame.camera.transform
        self.imageWidth = bufferWidth
        self.imageHeight = bufferHeight
        self.fx = Double(intrinsics.columns.0.x) * scaleX
        self.fy = Double(intrinsics.columns.1.y) * scaleY
        self.cx = Double(intrinsics.columns.2.x) * scaleX
        self.cy = Double(intrinsics.columns.2.y) * scaleY
        self.planeOrigin = SIMD3<Float>(
            planeTransform.columns.3.x,
            planeTransform.columns.3.y,
            planeTransform.columns.3.z
        )
        self.planeNormal = simd_normalize(normal)
        self.planeXAxis = simd_normalize(xAxis)
        self.planeYAxis = simd_normalize(yAxis)
    }

    var measuredArea: MillimeterSize {
        let corners = [
            CGPoint(x: 0.055, y: 0.055),
            CGPoint(x: 0.945, y: 0.055),
            CGPoint(x: 0.945, y: 0.945),
            CGPoint(x: 0.055, y: 0.945)
        ].compactMap { metricPoint($0) }
        guard corners.count == 4 else { return MillimeterSize(width: 0, height: 0) }
        let bounds = BoundingBox2D(points: corners)
        return MillimeterSize(width: bounds.width, height: bounds.height)
    }

    func metricPolygon(
        for visionPoints: [CGPoint],
        planeOffsetMeters: Float = 0
    ) -> Polygon2D? {
        let metricPoints = visionPoints.compactMap {
            metricPoint($0, planeOffsetMeters: planeOffsetMeters)
        }
        guard metricPoints.count >= 3 else { return nil }
        return PolygonGeometry.cleaned(Polygon2D(vertices: metricPoints))
    }

    /// Converts a Vision normalized point (origin at lower-left) directly to a
    /// calibrated camera ray and intersects that ray with the LiDAR desk plane.
    /// No preview crop, UIKit point size, or display orientation participates.
    private func metricPoint(
        _ point: CGPoint,
        planeOffsetMeters: Float = 0
    ) -> Vec2? {
        let pixelX = Double(point.x) * imageWidth
        let pixelY = (1 - Double(point.y)) * imageHeight
        let cameraRay = SIMD4<Float>(
            Float((pixelX - cx) / fx),
            Float(-(pixelY - cy) / fy),
            -1,
            0
        )
        let worldDirection4 = cameraTransform * cameraRay
        let worldDirection = simd_normalize(SIMD3<Float>(
            worldDirection4.x,
            worldDirection4.y,
            worldDirection4.z
        ))
        let cameraOrigin = SIMD3<Float>(
            cameraTransform.columns.3.x,
            cameraTransform.columns.3.y,
            cameraTransform.columns.3.z
        )
        let denominator = simd_dot(worldDirection, planeNormal)
        guard abs(denominator) > 1e-5 else { return nil }
        // Opaque/translucent glass may have a trustworthy LiDAR top-surface
        // height. Intersect with that parallel plane to remove the slight
        // perspective enlargement caused by extending an elevated edge down
        // to the desk. Transparent pieces safely fall back to the desk plane.
        let targetPlaneOrigin = planeOrigin + planeNormal * max(0, planeOffsetMeters)
        let distance = simd_dot(targetPlaneOrigin - cameraOrigin, planeNormal) / denominator
        guard distance.isFinite, distance > 0.05, distance < 2.0 else { return nil }
        let worldPoint = cameraOrigin + worldDirection * distance
        let offset = worldPoint - targetPlaneOrigin
        return Vec2(
            x: Double(simd_dot(offset, planeXAxis)) * 1_000,
            y: Double(simd_dot(offset, planeYAxis)) * 1_000
        )
    }
}

/// Projects an image contour with the synchronized LiDAR range at each point.
/// This avoids extending an elevated glass edge down to the desk plane, which
/// makes thick pieces appear too large. Neighboring depth samples are used only
/// to recover the range at an edge; the original RGB contour ray is retained so
/// the physical outline is not quantized to the low-resolution depth grid.
private struct DepthMetricProjection {
    let width: Int
    let height: Int
    let depths: [Float]
    let confidences: [UInt8]?
    let cameraTransform: simd_float4x4
    let fx: Float
    let fy: Float
    let cx: Float
    let cy: Float
    let planeOrigin: SIMD3<Float>
    let planeNormal: SIMD3<Float>
    let planeXAxis: SIMD3<Float>
    let planeYAxis: SIMD3<Float>

    init?(frame: ARFrame, depth: ARDepthData, planeTransform: simd_float4x4) {
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else {
            return nil
        }

        let mapWidth = CVPixelBufferGetWidth(map)
        let mapHeight = CVPixelBufferGetHeight(map)
        guard mapWidth > 8, mapHeight > 8 else { return nil }

        CVPixelBufferLockBaseAddress(map, .readOnly)
        guard let depthBase = CVPixelBufferGetBaseAddress(map) else {
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
            return nil
        }
        let depthStride = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float32>.stride
        let depthPixels = depthBase.assumingMemoryBound(to: Float32.self)
        var copiedDepths = Array(repeating: Float.nan, count: mapWidth * mapHeight)
        for y in 0..<mapHeight {
            for x in 0..<mapWidth {
                copiedDepths[y * mapWidth + x] = depthPixels[y * depthStride + x]
            }
        }
        CVPixelBufferUnlockBaseAddress(map, .readOnly)

        var copiedConfidences: [UInt8]?
        if let confidenceMap = depth.confidenceMap,
           CVPixelBufferGetWidth(confidenceMap) == mapWidth,
           CVPixelBufferGetHeight(confidenceMap) == mapHeight {
            CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
            if let confidenceBase = CVPixelBufferGetBaseAddress(confidenceMap) {
                let confidenceStride = CVPixelBufferGetBytesPerRow(confidenceMap)
                let confidencePixels = confidenceBase.assumingMemoryBound(to: UInt8.self)
                var values = Array(repeating: UInt8(0), count: mapWidth * mapHeight)
                for y in 0..<mapHeight {
                    for x in 0..<mapWidth {
                        values[y * mapWidth + x] = confidencePixels[y * confidenceStride + x]
                    }
                }
                copiedConfidences = values
            }
            CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
        }

        let calibrationWidth = max(1, Float(frame.camera.imageResolution.width))
        let calibrationHeight = max(1, Float(frame.camera.imageResolution.height))
        let scaleX = Float(mapWidth) / calibrationWidth
        let scaleY = Float(mapHeight) / calibrationHeight
        let intrinsics = frame.camera.intrinsics
        let scaledFX = intrinsics.columns.0.x * scaleX
        let scaledFY = intrinsics.columns.1.y * scaleY
        guard scaledFX > 1, scaledFY > 1 else { return nil }

        let normal = SIMD3<Float>(
            planeTransform.columns.1.x,
            planeTransform.columns.1.y,
            planeTransform.columns.1.z
        )
        let xAxis = SIMD3<Float>(
            planeTransform.columns.0.x,
            planeTransform.columns.0.y,
            planeTransform.columns.0.z
        )
        let yAxis = SIMD3<Float>(
            planeTransform.columns.2.x,
            planeTransform.columns.2.y,
            planeTransform.columns.2.z
        )
        guard simd_length_squared(normal) > 0.9,
              simd_length_squared(xAxis) > 0.9,
              simd_length_squared(yAxis) > 0.9 else { return nil }

        self.width = mapWidth
        self.height = mapHeight
        self.depths = copiedDepths
        self.confidences = copiedConfidences
        self.cameraTransform = frame.camera.transform
        self.fx = scaledFX
        self.fy = scaledFY
        self.cx = intrinsics.columns.2.x * scaleX
        self.cy = intrinsics.columns.2.y * scaleY
        self.planeOrigin = SIMD3<Float>(
            planeTransform.columns.3.x,
            planeTransform.columns.3.y,
            planeTransform.columns.3.z
        )
        self.planeNormal = simd_normalize(normal)
        self.planeXAxis = simd_normalize(xAxis)
        self.planeYAxis = simd_normalize(yAxis)
    }

    func metricPolygon(for visionPoints: [CGPoint]) -> Polygon2D? {
        let projected = visionPoints.compactMap { metricPoint($0) }
        let required = max(3, Int(ceil(Double(visionPoints.count) * 0.70)))
        guard projected.count >= required else { return nil }
        return PolygonGeometry.cleaned(Polygon2D(vertices: projected))
    }

    /// Returns a conservative top-surface offset only when the interior of a
    /// colored contour contains enough medium/high-confidence LiDAR samples.
    /// Invalid/background returns from transparent glass therefore never alter
    /// the RGB footprint scale.
    func medianObjectHeight(in bounds: BoundingBox2D) -> Float? {
        let insetX = bounds.width * 0.20
        let insetY = bounds.height * 0.20
        let minX = max(0, min(width - 1, Int(((bounds.min.x + insetX) * Double(width - 1)).rounded())))
        let maxX = max(0, min(width - 1, Int(((bounds.max.x - insetX) * Double(width - 1)).rounded())))
        let minY = max(0, min(height - 1, Int(((1 - bounds.max.y + insetY) * Double(height - 1)).rounded())))
        let maxY = max(0, min(height - 1, Int(((1 - bounds.min.y - insetY) * Double(height - 1)).rounded())))
        guard maxX > minX, maxY > minY else { return nil }

        let step = max(1, min(maxX - minX, maxY - minY) / 12)
        var values: [Float] = []
        var sampled = 0
        for y in stride(from: minY, through: maxY, by: step) {
            for x in stride(from: minX, through: maxX, by: step) {
                sampled += 1
                let index = y * width + x
                let confidence = confidences?[index] ?? UInt8(ARConfidenceLevel.high.rawValue)
                guard confidence >= UInt8(ARConfidenceLevel.medium.rawValue) else { continue }
                let depth = depths[index]
                guard depth.isFinite, depth >= 0.18, depth <= 1.80 else { continue }
                let world = cameraTransform * cameraPoint(
                    x: Float(x),
                    y: Float(y),
                    depth: depth
                )
                let position = SIMD3<Float>(world.x, world.y, world.z)
                let height = simd_dot(position - planeOrigin, planeNormal)
                if height >= 0.0012, height <= 0.020 {
                    values.append(height)
                }
            }
        }
        guard values.count >= max(8, sampled / 5) else { return nil }
        values.sort()
        let median = values[values.count / 2]
        let deviations = values.map { abs($0 - median) }.sorted()
        let mad = deviations[deviations.count / 2]
        guard mad <= 0.0035 else { return nil }
        return median
    }

    private func metricPoint(_ point: CGPoint) -> Vec2? {
        let pixelX = min(width - 1, max(0, Int((Double(point.x) * Double(width - 1)).rounded())))
        let pixelY = min(height - 1, max(0, Int(((1 - Double(point.y)) * Double(height - 1)).rounded())))

        var selectedDepth: Float?
        var selectedDistance = Int.max
        var selectedConfidence: UInt8 = 0

        // The depth/RGB registration is normally exact. A two-pixel search is
        // enough for a contour lying on the object/desk boundary without ever
        // reaching a different piece (pieces are required to be 2 cm apart).
        for dy in -2...2 {
            for dx in -2...2 {
                let x = pixelX + dx
                let y = pixelY + dy
                guard x >= 0, x < width, y >= 0, y < height else { continue }
                let index = y * width + x
                let confidence = confidences?[index] ?? UInt8(ARConfidenceLevel.high.rawValue)
                guard confidence >= UInt8(ARConfidenceLevel.medium.rawValue) else { continue }
                let value = depths[index]
                guard value.isFinite, value >= 0.22, value <= 1.60 else { continue }

                let sample = cameraPoint(x: Float(x), y: Float(y), depth: value)
                let worldSample = cameraTransform * sample
                let samplePosition = SIMD3<Float>(worldSample.x, worldSample.y, worldSample.z)
                let heightAboveDesk = simd_dot(samplePosition - planeOrigin, planeNormal)
                guard heightAboveDesk >= 0.0015, heightAboveDesk <= 0.060 else { continue }

                let distance = dx * dx + dy * dy
                if distance < selectedDistance
                    || (distance == selectedDistance && confidence > selectedConfidence) {
                    selectedDepth = value
                    selectedDistance = distance
                    selectedConfidence = confidence
                }
            }
        }

        guard let selectedDepth else { return nil }
        // Keep the precise RGB/mask boundary ray and borrow only the registered
        // LiDAR range from the nearest trustworthy object pixel.
        let cameraPoint = cameraPoint(
            x: Float(pixelX),
            y: Float(pixelY),
            depth: selectedDepth
        )
        let world = cameraTransform * cameraPoint
        let worldPosition = SIMD3<Float>(world.x, world.y, world.z)
        let offset = worldPosition - planeOrigin
        return Vec2(
            x: Double(simd_dot(offset, planeXAxis)) * 1_000,
            y: Double(simd_dot(offset, planeYAxis)) * 1_000
        )
    }

    private func cameraPoint(x: Float, y: Float, depth: Float) -> SIMD4<Float> {
        SIMD4<Float>(
            (x - cx) / fx * depth,
            -(y - cy) / fy * depth,
            -depth,
            1
        )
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
        // Apple Vision never restores detail after an input is downscaled.
        // A 1024-pixel color mask halves the contour quantization error of the
        // previous 512-pixel mask while remaining practical for the iPad burst.
        let scale = min(1, 1_024 / max(extent.width, extent.height))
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
                let actualMaximum = max(actual.r, max(actual.g, actual.b))
                let actualMinimum = min(actual.r, min(actual.g, actual.b))
                let backgroundMaximum = max(background.r, max(background.g, background.b))
                let backgroundMinimum = min(background.r, min(background.g, background.b))
                let actualChroma = actualMaximum - actualMinimum
                let backgroundChroma = backgroundMaximum - backgroundMinimum
                let actualTotal = max(1, actual.r + actual.g + actual.b)
                let backgroundTotal = max(1, background.r + background.g + background.b)
                let actualSaturation = actualChroma / max(1, actualMaximum)
                let backgroundSaturation = backgroundChroma / max(1, backgroundMaximum)
                let actualLuminance = actual.r * 0.2126 + actual.g * 0.7152 + actual.b * 0.0722
                let backgroundLuminance = background.r * 0.2126
                    + background.g * 0.7152
                    + background.b * 0.0722
                let luminanceRatio = actualLuminance / max(8, backgroundLuminance)
                let chromaticShift = sqrt(
                    pow(actual.r / actualTotal - background.r / backgroundTotal, 2)
                        + pow(actual.g / actualTotal - background.g / backgroundTotal, 2)
                        + pow(actual.b / actualTotal - background.b / backgroundTotal, 2)
                )

                let saturationFloor = max(0.055, backgroundSaturation + 0.025)
                let coloredTint = actualChroma >= max(8, backgroundChroma + 4)
                    && actualSaturation >= saturationFloor
                    && chromaticShift >= 0.015
                    && residual >= 11
                let changedHue = chromaticShift >= 0.030
                    && actualSaturation >= max(0.050, backgroundSaturation + 0.018)
                    && residual >= 17
                let strongColorResidual = residual >= 38
                    && chromaticShift >= 0.019
                    && actualSaturation >= 0.065

                // A desk shadow lowers all three channels together. Earlier
                // versions accepted it whenever illumination changed the RGB
                // ratios slightly, stretching a 50 mm piece to 70+ mm. Preserve
                // genuinely dark saturated glass, but reject neutral/weakly
                // tinted darkening even under a strong lighting gradient.
                let allChannelsDarker = dr < -9 && dg < -9 && db < -9
                let castShadow = allChannelsDarker
                    && luminanceRatio < 0.80
                    && actualLuminance < backgroundLuminance - 16
                    && actualSaturation < max(0.30, backgroundSaturation + 0.14)

                if (coloredTint || changedHue || strongColorResidual) && !castShadow {
                    mask[x, y] = 255
                }
            }
        }

        // One-pixel cleanup removes camera noise without growing the silhouette
        // into the neighboring cast shadow. At the 512 px analysis scale a
        // radius of three was visibly inflating every physical dimension.
        mask = mask.opened(radius: 1).closed(radius: 1)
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
        var attributes: [CFString: Any] = [:]
        if pixelFormat == kCVPixelFormatType_32BGRA {
            attributes[kCVPixelBufferCGImageCompatibilityKey] = true
            attributes[kCVPixelBufferCGBitmapContextCompatibilityKey] = true
        }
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
