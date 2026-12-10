import Foundation

@MainActor
protocol ExperienceCaptureService: AnyObject {
    var sourceName: String { get }
    var isDemo: Bool { get }

    func prepare() async throws
    func capture(configuration: ExperienceConfiguration) async throws -> RecognitionDraft
}

@MainActor
protocol ExperienceNestingService: AnyObject {
    var serviceName: String { get }
    var isDemo: Bool { get }

    func solve(
        pieces: [RecognizedSeaGlass],
        configuration: ExperienceConfiguration,
        onSnapshot: @escaping (NestingSnapshot) -> Void
    ) async throws -> NestingRecommendation
}

@MainActor
final class DemoCaptureService: ExperienceCaptureService {
    let sourceName = "데모 측정"
    let isDemo = true

    func prepare() async throws {
        try await Task.sleep(nanoseconds: 180_000_000)
    }

    func capture(configuration: ExperienceConfiguration) async throws -> RecognitionDraft {
        try await Task.sleep(nanoseconds: 520_000_000)

        let sharedOutline = [
            NormalizedPoint(x: 0.12, y: 0.18),
            NormalizedPoint(x: 0.48, y: 0.03),
            NormalizedPoint(x: 0.86, y: 0.16),
            NormalizedPoint(x: 0.98, y: 0.55),
            NormalizedPoint(x: 0.72, y: 0.93),
            NormalizedPoint(x: 0.28, y: 0.98),
            NormalizedPoint(x: 0.03, y: 0.63)
        ]

        let pieces = [
            RecognizedSeaGlass(label: "바다유리 1", size: .init(width: 25, height: 20), outline: sharedOutline, confidence: 0.97, color: .aqua),
            RecognizedSeaGlass(label: "바다유리 2", size: .init(width: 22, height: 27), outline: sharedOutline.rotated(by: 2), confidence: 0.94, color: .cobalt),
            RecognizedSeaGlass(label: "바다유리 3", size: .init(width: 27, height: 19), outline: sharedOutline.rotated(by: 4), confidence: 0.96, color: .jade),
            RecognizedSeaGlass(label: "바다유리 4", size: .init(width: 19, height: 22), outline: sharedOutline.rotated(by: 1), confidence: 0.91, color: .amber),
            RecognizedSeaGlass(label: "바다유리 5", size: .init(width: 24, height: 24), outline: sharedOutline.rotated(by: 3), confidence: 0.93, color: .seafoam),
            RecognizedSeaGlass(label: "바다유리 6", size: .init(width: 18, height: 25), outline: sharedOutline.rotated(by: 5), confidence: 0.89, color: .clear)
        ]

        return RecognitionDraft(
            pieces: pieces,
            measuredArea: MillimeterSize(width: 240, height: 180),
            capturedAt: Date(),
            sourceDescription: "센서 연결 전 체험 흐름을 확인하는 데모 데이터"
        )
    }
}

@MainActor
final class DemoNestingService: ExperienceNestingService {
    let serviceName = "데모 후보 탐색기"
    let isDemo = true

    func solve(
        pieces: [RecognizedSeaGlass],
        configuration: ExperienceConfiguration,
        onSnapshot: @escaping (NestingSnapshot) -> Void
    ) async throws -> NestingRecommendation {
        guard !pieces.isEmpty else { throw ExperienceServiceError.noPieces }

        let startedAt = Date()
        let frame = configuration.frameSize
        let margin = configuration.edgeMargin
        let snapshotCount = configuration.reduceMotion ? 7 : 18
        let candidateLimit = configuration.candidateBudget.rawValue
        let targets = targetPlacements(for: pieces, frame: frame, margin: margin, allowsRotation: configuration.allowsRotation)

        for sequence in 1...snapshotCount {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: configuration.reduceMotion ? 125_000_000 : 92_000_000)

            let progress = Double(sequence) / Double(snapshotCount)
            let placements = candidatePlacements(
                targets: targets,
                pieces: pieces,
                frame: frame,
                progress: progress,
                sequence: sequence,
                allowsRotation: configuration.allowsRotation
            )
            let status = statusCopy(for: progress)
            onSnapshot(
                NestingSnapshot(
                    sequence: sequence,
                    candidateIndex: min(candidateLimit, Int((Double(candidateLimit) * progress).rounded())),
                    candidateLimit: candidateLimit,
                    progress: progress,
                    statusTitle: status.title,
                    statusDetail: status.detail,
                    placements: placements,
                    currentScore: min(0.94, 0.38 + progress * 0.54)
                )
            )
        }

        let pieceArea = pieces.reduce(0.0) { partial, piece in
            partial + piece.size.width * piece.size.height * 0.72
        }
        let usableArea = max(1, (frame.width - margin * 2) * (frame.height - margin * 2))

        return NestingRecommendation(
            placements: targets,
            exploredCandidates: candidateLimit,
            fillRatio: min(0.99, pieceArea / usableArea),
            elapsedSeconds: Date().timeIntervalSince(startedAt),
            explanation: "설정한 후보 수 안에서 충돌이 적고 여백이 고른 배치를 골랐습니다.",
            isDemo: true
        )
    }

    private func targetPlacements(
        for pieces: [RecognizedSeaGlass],
        frame: MillimeterSize,
        margin: Double,
        allowsRotation: Bool
    ) -> [PiecePlacement] {
        let columns = pieces.count <= 4 ? 2 : 3
        let rows = Int(ceil(Double(pieces.count) / Double(columns)))
        let usableWidth = max(1, frame.width - margin * 2)
        let usableHeight = max(1, frame.height - margin * 2)
        let cellWidth = usableWidth / Double(columns)
        let cellHeight = usableHeight / Double(rows)

        return pieces.enumerated().map { index, piece in
            let column = index % columns
            let row = index / columns
            let rotation = allowsRotation && index.isMultiple(of: 2) ? Double((index % 3) * 15) : 0
            return PiecePlacement(
                pieceID: piece.id,
                originX: margin + Double(column) * cellWidth + max(0, (cellWidth - piece.size.width) / 2),
                originY: margin + Double(row) * cellHeight + max(0, (cellHeight - piece.size.height) / 2),
                rotationDegrees: rotation
            )
        }
    }

    private func candidatePlacements(
        targets: [PiecePlacement],
        pieces: [RecognizedSeaGlass],
        frame: MillimeterSize,
        progress: Double,
        sequence: Int,
        allowsRotation: Bool
    ) -> [PiecePlacement] {
        zip(targets, pieces).enumerated().map { index, pair in
            let (target, piece) = pair
            let seedX = Double((index * 37 + 11) % 83) / 83.0 * max(1, frame.width - piece.size.width)
            let seedY = Double((index * 53 + 7) % 79) / 79.0 * max(1, frame.height - piece.size.height)
            let settling = pow(progress, 0.72)
            let wobble = (1 - progress) * sin(Double(sequence + index) * 1.37) * 4.5

            return PiecePlacement(
                pieceID: target.pieceID,
                originX: seedX + (target.originX - seedX) * settling + wobble,
                originY: seedY + (target.originY - seedY) * settling - wobble * 0.55,
                rotationDegrees: allowsRotation
                    ? Double((index * 47 + sequence * 19) % 180) * (1 - progress) + target.rotationDegrees * progress
                    : 0
            )
        }
    }

    private func statusCopy(for progress: Double) -> (title: String, detail: String) {
        switch progress {
        case ..<0.24:
            ("외곽선 관계를 정리하고 있어요", "겹치지 않아야 하는 영역을 후보별로 준비합니다.")
        case ..<0.56:
            ("후보 배치를 비교하고 있어요", "위치와 회전을 바꾸며 더 나은 조합을 찾습니다.")
        case ..<0.84:
            ("빈 공간을 다시 살피고 있어요", "작은 틈에 들어갈 수 있는 바다유리를 확인합니다.")
        default:
            ("추천안을 다듬고 있어요", "여백과 충돌 여부를 마지막으로 확인합니다.")
        }
    }
}

private extension Array {
    func rotated(by amount: Int) -> [Element] {
        guard !isEmpty else { return self }
        let shift = ((amount % count) + count) % count
        return Array(self[shift...]) + Array(self[..<shift])
    }
}
