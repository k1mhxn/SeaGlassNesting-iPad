import Foundation

struct MillimeterSize: Codable, Equatable, Hashable, Sendable {
    var width: Double
    var height: Double

    static let coasterDefault = MillimeterSize(width: 90, height: 90)
}

struct NormalizedPoint: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
}

enum SeaGlassColorToken: String, Codable, CaseIterable, Sendable {
    case aqua
    case cobalt
    case jade
    case amber
    case seafoam
    case clear
}

struct RecognizedSeaGlass: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    var label: String
    var size: MillimeterSize
    var outline: [NormalizedPoint]
    var confidence: Double
    var color: SeaGlassColorToken
    var isIncluded: Bool

    init(
        id: UUID = UUID(),
        label: String,
        size: MillimeterSize,
        outline: [NormalizedPoint],
        confidence: Double,
        color: SeaGlassColorToken,
        isIncluded: Bool = true
    ) {
        self.id = id
        self.label = label
        self.size = size
        self.outline = outline
        self.confidence = confidence
        self.color = color
        self.isIncluded = isIncluded
    }
}

struct RecognitionDraft: Equatable, Sendable {
    var pieces: [RecognizedSeaGlass]
    var measuredArea: MillimeterSize
    var capturedAt: Date
    var sourceDescription: String
}

struct PiecePlacement: Identifiable, Equatable, Sendable {
    var id: UUID { pieceID }
    let pieceID: UUID
    var originX: Double
    var originY: Double
    var rotationDegrees: Double
    /// When present, this is the exact solver-rotated polygon used for collision
    /// checks. Keeping it with the placement prevents the result illustration
    /// from drifting away from the geometry that was actually verified.
    var layoutSize: MillimeterSize? = nil
    var layoutOutline: [NormalizedPoint]? = nil
}

struct NestingSnapshot: Equatable, Sendable {
    var sequence: Int
    var candidateIndex: Int
    var candidateLimit: Int
    var progress: Double
    var statusTitle: String
    var statusDetail: String
    var placements: [PiecePlacement]
    var currentScore: Double

    static func preparing(candidateLimit: Int) -> NestingSnapshot {
        NestingSnapshot(
            sequence: 0,
            candidateIndex: 0,
            candidateLimit: candidateLimit,
            progress: 0,
            statusTitle: "계산을 준비하고 있어요",
            statusDetail: "바다유리 외곽선과 틀의 여백을 확인합니다.",
            placements: [],
            currentScore: 0
        )
    }
}

struct NestingRecommendation: Equatable, Sendable {
    var placements: [PiecePlacement]
    var exploredCandidates: Int
    var fillRatio: Double
    var elapsedSeconds: Double
    var explanation: String
    var isDemo: Bool
}

enum CandidateBudget: Int, Codable, CaseIterable, Identifiable, Sendable {
    case quick = 800
    case balanced = 2_400
    case thorough = 8_000

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .quick: "빠르게"
        case .balanced: "균형 있게"
        case .thorough: "더 꼼꼼히"
        }
    }

    var detail: String {
        switch self {
        case .quick: "대기 줄이 길 때"
        case .balanced: "일반 체험에 권장"
        case .thorough: "시간이 여유로울 때"
        }
    }

    /// The raw value is kept stable for backward-compatible settings decoding.
    /// Real search work scales with the number of selected pieces so the solver
    /// is not accidentally tuned only for a four-piece demonstration.
    func evaluationLimit(for pieceCount: Int) -> Int {
        let count = max(1, pieceCount)
        switch self {
        case .quick:
            return max(6_000, count * 1_500)
        case .balanced:
            return max(20_000, count * 4_000)
        case .thorough:
            return max(60_000, count * 9_000)
        }
    }
}

struct ExperienceConfiguration: Codable, Equatable, Sendable {
    var frameSize: MillimeterSize = .coasterDefault
    var edgeMargin: Double = 3
    var pieceGap: Double = 1.5
    var expectedPieceCount: Int = 6
    var allowsRotation = true
    var candidateBudget: CandidateBudget = .balanced
    var reduceMotion = false

    init(
        frameSize: MillimeterSize = .coasterDefault,
        edgeMargin: Double = 3,
        pieceGap: Double = 1.5,
        expectedPieceCount: Int = 6,
        allowsRotation: Bool = true,
        candidateBudget: CandidateBudget = .balanced,
        reduceMotion: Bool = false
    ) {
        self.frameSize = frameSize
        self.edgeMargin = edgeMargin
        self.pieceGap = pieceGap
        self.expectedPieceCount = min(20, max(1, expectedPieceCount))
        self.allowsRotation = allowsRotation
        self.candidateBudget = candidateBudget
        self.reduceMotion = reduceMotion
    }

    private enum CodingKeys: String, CodingKey {
        case frameSize
        case edgeMargin
        case pieceGap
        case expectedPieceCount
        case allowsRotation
        case candidateBudget
        case reduceMotion
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            frameSize: try values.decodeIfPresent(MillimeterSize.self, forKey: .frameSize) ?? .coasterDefault,
            edgeMargin: try values.decodeIfPresent(Double.self, forKey: .edgeMargin) ?? 3,
            pieceGap: try values.decodeIfPresent(Double.self, forKey: .pieceGap) ?? 1.5,
            expectedPieceCount: try values.decodeIfPresent(Int.self, forKey: .expectedPieceCount) ?? 6,
            allowsRotation: try values.decodeIfPresent(Bool.self, forKey: .allowsRotation) ?? true,
            candidateBudget: try values.decodeIfPresent(CandidateBudget.self, forKey: .candidateBudget) ?? .balanced,
            reduceMotion: try values.decodeIfPresent(Bool.self, forKey: .reduceMotion) ?? false
        )
    }

    static let `default` = ExperienceConfiguration()

    private static let defaultsKey = "SeaGlassNesting.ExperienceConfiguration.v1"

    static func load(from defaults: UserDefaults = .standard) -> ExperienceConfiguration {
        guard
            let data = defaults.data(forKey: defaultsKey),
            let value = try? JSONDecoder().decode(ExperienceConfiguration.self, from: data)
        else {
            return .default
        }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

enum ExperienceStep: Equatable {
    case welcome
    case intro
    case capture
    case review
    case solving
    case result
}

enum ExperienceServiceError: LocalizedError {
    case captureUnavailable
    case lidarUnsupported
    case trackingNotReady
    case noStablePlane
    case noContours
    case noPieces
    case pieceCountMismatch(expected: Int, actual: Int)
    case notAllPiecesFit(expected: Int, placed: Int)
    case calculationFailed

    var errorDescription: String? {
        switch self {
        case .captureUnavailable:
            "카메라와 깊이 센서를 준비하지 못했습니다. 잠시 후 다시 시도해 주세요."
        case .lidarUnsupported:
            "이 기기에서는 LiDAR 깊이 측정을 사용할 수 없습니다. iPad Pro LiDAR 모델인지 확인해 주세요."
        case .trackingNotReady:
            "카메라 추적이 아직 안정되지 않았어요. Apple 측정 앱처럼 iPad를 천천히 좌우로 움직여 책상과 주변을 먼저 스캔한 뒤 다시 촬영해 주세요."
        case .noStablePlane:
            "측정 기준면을 아직 충분히 안정화하지 못했어요. iPad를 천천히 움직여 책상을 2~3초 스캔하고, 책상이 화면에 넓게 보이도록 30~90 cm 위에서 평행하게 멈춘 뒤 다시 촬영해 주세요."
        case .noContours:
            "색이 있는 바다유리를 찾지 못했어요. 조각이 서로 닿지 않게 놓고, 손과 다른 물건을 치운 뒤 조각 전체가 측정 영역 안에 보이도록 다시 촬영해 주세요."
        case .noPieces:
            "계산에 사용할 바다유리를 한 개 이상 선택해 주세요."
        case let .pieceCountMismatch(expected, actual):
            "운영 설정은 바다유리 \(expected)개입니다. 현재 계산에 포함된 조각은 \(actual)개예요. 정확히 \(expected)개를 선택하거나 다시 촬영해 주세요."
        case let .notAllPiecesFit(expected, placed):
            "바다유리 \(expected)개를 원형 티코스터 안에 모두 배치할 수 있는 안을 찾지 못했습니다(현재 최고 \(placed)개). 티코스터 지름이나 조각 사이 간격을 확인하고, 회전 허용 또는 ‘더 꼼꼼히’를 선택한 뒤 다시 계산해 주세요."
        case .calculationFailed:
            "추천 배치를 계산하지 못했습니다. 설정을 확인하고 다시 시도해 주세요."
        }
    }
}
