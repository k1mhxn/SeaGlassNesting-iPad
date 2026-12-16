import Foundation
import SwiftUI

@MainActor
final class ExperienceModel: ObservableObject {
    @Published var step: ExperienceStep = .welcome
    @Published var configuration: ExperienceConfiguration {
        didSet { configuration.save() }
    }
    @Published var recognitionDraft: RecognitionDraft?
    @Published var currentSnapshot: NestingSnapshot?
    @Published var recommendation: NestingRecommendation?
    @Published var isWorking = false
    @Published var isSettingsPresented = false
    @Published var errorMessage: String?

    private(set) var captureService: ExperienceCaptureService
    private(set) var nestingService: ExperienceNestingService

    private var solvingTask: Task<Void, Never>?
    private var pendingDemoExperience = false

    init(
        configuration: ExperienceConfiguration = .load(),
        captureService: ExperienceCaptureService? = nil,
        nestingService: ExperienceNestingService? = nil
    ) {
        self.configuration = configuration
        self.captureService = captureService ?? ARKitCaptureService()
        self.nestingService = nestingService ?? CoreNestingService()
    }

    var includedPieces: [RecognizedSeaGlass] {
        recognitionDraft?.pieces.filter(\.isIncluded) ?? []
    }

    var hasExpectedPieceCount: Bool {
        includedPieces.count == configuration.expectedPieceCount
    }

    var pieceCountValidationMessage: String? {
        let expected = configuration.expectedPieceCount
        let actual = includedPieces.count
        guard actual != expected else { return nil }
        if actual < expected {
            return "설정한 \(expected)개보다 \(expected - actual)개 부족합니다. 바다유리를 다시 펼쳐 촬영해 주세요."
        }
        return "설정한 \(expected)개보다 \(actual - expected)개 많습니다. 잘못 인식된 윤곽만 눌러 제외해 주세요."
    }

    var isDemo: Bool {
        captureService.isDemo || nestingService.isDemo
    }

    func beginExperience() {
        errorMessage = nil
        pendingDemoExperience = false
        step = .intro
    }

    func beginDemoExperience() {
        errorMessage = nil
        pendingDemoExperience = true
        step = .intro
    }

    func finishIntro() {
        guard step == .intro else { return }
        captureService = pendingDemoExperience
            ? DemoCaptureService()
            : ARKitCaptureService()
        nestingService = CoreNestingService()
        step = .capture
    }

    func capture() async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }

        do {
            try await captureService.prepare()
            recognitionDraft = try await captureService.capture(configuration: configuration)
            step = .review
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePiece(_ id: UUID) {
        guard let index = recognitionDraft?.pieces.firstIndex(where: { $0.id == id }) else { return }
        recognitionDraft?.pieces[index].isIncluded.toggle()
    }

    func updatePiece(_ piece: RecognizedSeaGlass) {
        guard let index = recognitionDraft?.pieces.firstIndex(where: { $0.id == piece.id }) else { return }
        recognitionDraft?.pieces[index] = piece
    }

    func retake() {
        recognitionDraft = nil
        currentSnapshot = nil
        recommendation = nil
        errorMessage = nil
        step = .capture
    }

    func startSolving() {
        guard !includedPieces.isEmpty else {
            errorMessage = ExperienceServiceError.noPieces.localizedDescription
            return
        }
        guard hasExpectedPieceCount else {
            errorMessage = ExperienceServiceError.pieceCountMismatch(
                expected: configuration.expectedPieceCount,
                actual: includedPieces.count
            ).localizedDescription
            return
        }

        solvingTask?.cancel()
        errorMessage = nil
        recommendation = nil
        currentSnapshot = .preparing(
            candidateLimit: configuration.candidateBudget.evaluationLimit(for: includedPieces.count)
        )
        step = .solving
        isWorking = true

        let pieces = includedPieces
        let configuration = configuration
        solvingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await nestingService.solve(
                    pieces: pieces,
                    configuration: configuration
                ) { [weak self] snapshot in
                    withAnimation(configuration.reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        self?.currentSnapshot = snapshot
                    }
                }
                try Task.checkCancellation()
                recommendation = result
                isWorking = false
                step = .result
            } catch is CancellationError {
                isWorking = false
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
                step = .review
            }
        }
    }

    func cancelSolving() {
        solvingTask?.cancel()
        solvingTask = nil
        isWorking = false
        currentSnapshot = nil
        step = .review
    }

    func returnToReview() {
        recommendation = nil
        currentSnapshot = nil
        errorMessage = nil
        step = .review
    }

    func startOver() {
        solvingTask?.cancel()
        solvingTask = nil
        recognitionDraft = nil
        currentSnapshot = nil
        recommendation = nil
        errorMessage = nil
        isWorking = false
        pendingDemoExperience = false
        step = .welcome
    }
}
