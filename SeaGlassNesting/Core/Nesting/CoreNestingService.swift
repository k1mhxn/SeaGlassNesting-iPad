import Foundation

@MainActor
final class CoreNestingService: ExperienceNestingService {
    let serviceName = "NFP·민코프스키 탐색기"
    let isDemo = false

    func solve(
        pieces: [RecognizedSeaGlass],
        configuration: ExperienceConfiguration,
        onSnapshot: @escaping (NestingSnapshot) -> Void
    ) async throws -> NestingRecommendation {
        guard !pieces.isEmpty else { throw ExperienceServiceError.noPieces }
        guard pieces.count == configuration.expectedPieceCount else {
            throw ExperienceServiceError.pieceCountMismatch(
                expected: configuration.expectedPieceCount,
                actual: pieces.count
            )
        }

        let nestingPieces = try pieces.map { piece in
            let vertices = piece.outline.map {
                Vec2(x: $0.x * piece.size.width, y: $0.y * piece.size.height)
            }
            let polygon = PolygonGeometry.cleaned(Polygon2D(vertices: vertices)).counterClockwise()
            try polygon.validated()
            return NestingPiece(id: piece.id, polygon: polygon)
        }

        let (rotationStep, beamWidth): (Int, Int) = {
            switch configuration.candidateBudget {
            case .quick: return (configuration.allowsRotation ? 90 : 360, 8)
            case .balanced: return (configuration.allowsRotation ? 45 : 360, 16)
            case .thorough: return (configuration.allowsRotation ? 30 : 360, 24)
            }
        }()
        let options = NestingOptions(
            rotationStepDegrees: rotationStep,
            clearance: configuration.pieceGap,
            candidateBudget: configuration.candidateBudget.evaluationLimit(for: pieces.count),
            beamWidth: beamWidth
        )
        let diameter = min(configuration.frameSize.width, configuration.frameSize.height)
        let container = NestingContainer.circle(
            diameter: diameter,
            edgeMargin: configuration.edgeMargin
        )

        let startedAt = Date()
        var sequence = 0
        let solver = BeamSearchNestSolver()
        let result = try await solver.solve(
            pieces: nestingPieces,
            container: container,
            options: options
        ) { progress in
            sequence += 1
            let copy = Self.statusCopy(for: progress.fraction)
            onSnapshot(
                NestingSnapshot(
                    sequence: sequence,
                    candidateIndex: progress.evaluatedCandidates,
                    candidateLimit: progress.candidateBudget,
                    progress: progress.fraction,
                    statusTitle: copy.title,
                    statusDetail: copy.detail,
                    placements: Self.displayPlacements(progress.bestPlacements, pieces: pieces),
                    currentScore: Double(progress.bestPlacements.count) / Double(max(1, pieces.count))
                )
            )
        }

        guard result.allPiecesPlaced, result.placements.count == pieces.count else {
            throw ExperienceServiceError.notAllPiecesFit(
                expected: pieces.count,
                placed: result.placements.count
            )
        }

        let pieceArea = nestingPieces.reduce(0) { $0 + $1.polygon.area }
        let usableRadius = max(0.001, diameter / 2 - configuration.edgeMargin)
        let usableArea = Double.pi * usableRadius * usableRadius
        let explanation = "선택한 바다유리 \(pieces.count)개를 모두 사용했습니다. 각 조각 쌍의 NFP를 민코프스키 합으로 계산해 충돌을 검사하고, 원형 티코스터 안에서 빈 공간이 작도록 중심 밀집도를 비교한 추천안입니다."

        return NestingRecommendation(
            placements: Self.displayPlacements(result.placements, pieces: pieces),
            exploredCandidates: result.evaluatedCandidates,
            fillRatio: min(1, pieceArea / usableArea),
            elapsedSeconds: Date().timeIntervalSince(startedAt),
            explanation: explanation + " 선택한 전체 윤곽 면적은 약 \(Int(pieceArea.rounded())) mm²입니다.",
            isDemo: false
        )
    }

    private static func displayPlacements(
        _ placements: [SolverPlacement],
        pieces: [RecognizedSeaGlass]
    ) -> [PiecePlacement] {
        placements.compactMap { placement in
            guard pieces.contains(where: { $0.id == placement.pieceID }) else { return nil }
            let localBounds = placement.polygon.bounds
            let layoutSize = MillimeterSize(
                width: max(0.001, localBounds.width),
                height: max(0.001, localBounds.height)
            )
            let layoutOutline = placement.polygon.vertices.map {
                NormalizedPoint(
                    x: ($0.x - localBounds.min.x) / layoutSize.width,
                    y: ($0.y - localBounds.min.y) / layoutSize.height
                )
            }
            return PiecePlacement(
                pieceID: placement.pieceID,
                originX: placement.origin.x + localBounds.min.x,
                originY: placement.origin.y + localBounds.min.y,
                rotationDegrees: placement.rotationDegrees,
                layoutSize: layoutSize,
                layoutOutline: layoutOutline
            )
        }
    }

    private static func statusCopy(for progress: Double) -> (title: String, detail: String) {
        switch progress {
        case ..<0.25:
            return ("NFP 충돌 영역을 만들고 있어요", "민코프스키 합으로 두 윤곽이 겹치는 상대 위치를 계산합니다.")
        case ..<0.70:
            return ("실제 배치 후보를 비교하고 있어요", "위치와 회전을 바꿔 가며 틀 밖·겹침·간격을 확인합니다.")
        default:
            return ("현재까지 가장 좋은 안을 검증해요", "직접 다각형 교차 검사로 마지막 안전 검사를 수행합니다.")
        }
    }
}
