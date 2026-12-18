import Foundation
import SwiftUI

struct ExperienceRootView: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        ZStack {
            BlueAmbientBackground(reduceMotion: model.configuration.reduceMotion)

            Group {
                switch model.step {
                case .welcome:
                    WelcomeScreen(model: model)
                case .intro:
                    ClubIntroScreen(model: model)
                case .capture:
                    CaptureScreen(model: model)
                case .review:
                    ReviewScreen(model: model)
                case .solving:
                    SolvingScreen(model: model)
                case .result:
                    ResultScreen(model: model)
                }
            }
            // The club intro is a true edge-to-edge video. Every interactive
            // booth screen keeps the existing safe visual margin.
            .padding(model.step == .intro ? 0 : 28)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .move(edge: .trailing)),
                removal: .opacity.combined(with: .scale(scale: 0.985))
            ))
            .animation(
                model.configuration.reduceMotion
                    ? nil
                    : .spring(response: 0.48, dampingFraction: 0.88),
                value: model.step
            )
        }
        .statusBarHidden(model.step == .intro)
        .sheet(isPresented: $model.isSettingsPresented) {
            SettingsScreen(model: model)
        }
        .alert(
            "진행할 수 없어요",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("확인", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "다시 시도해 주세요.")
        }
    }
}

private struct WelcomeScreen: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        HStack(spacing: 32) {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    ClubBrandMark()
                    Spacer()
                    Button {
                        model.isSettingsPresented = true
                    } label: {
                        Label("운영 설정", systemImage: "gearshape.fill")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }

                Spacer(minLength: 0)

                Text("공간 활용도 만점의 비결")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(SeaGlassTheme.ocean)
                Text("NFP와 민코프스키 합으로\n바다유리 키링 배치하기")
                    .font(.system(size: 48, weight: .black, design: .default))
                    .foregroundStyle(SeaGlassTheme.ink)
                    .minimumScaleFactor(0.75)
                Text("측정 매트 없이 온디바이스 AI로 색이 있는 바다유리를 찾고, LiDAR로 실측한 뒤 NFP와 민코프스키 합으로 원형 틀 안에 배치합니다.")
                    .font(.title3)
                    .foregroundStyle(SeaGlassTheme.mutedInk)
                    .fixedSize(horizontal: false, vertical: true)

                Label(
                    "촬영 후 원하는 바다유리를 직접 선택하고, 선택한 조각은 빠짐없이 배치",
                    systemImage: "hand.tap.fill"
                )
                .font(.headline.weight(.bold))
                .foregroundStyle(SeaGlassTheme.oceanDark)

                HStack(spacing: 14) {
                    Button {
                        model.beginExperience()
                    } label: {
                        Label("체험 시작하기", systemImage: "play.fill")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())

                    Button {
                        model.beginDemoExperience()
                    } label: {
                        Label("촬영 없이 데모", systemImage: "play.rectangle.fill")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }

                Text("권장: LiDAR가 있는 iPad Pro 12.9형 5·6세대 · 무늬가 적은 책상 · 유리 사이 2 cm 이상 · 부드러운 측면 조명")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(SeaGlassTheme.mutedInk)

                Text("시작하면 6초 동안 수학체험부 인트로가 재생된 뒤 측정 화면으로 이동합니다.")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(SeaGlassTheme.oceanDark)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ConceptJourneyCard()
                .frame(maxWidth: 430)
        }
    }
}

private struct ConceptJourneyCard: View {
    private let steps = [
        ("1", "인천항·인천공항", "제각각인 화물을 어떻게 더 많이 실을까?"),
        ("2", "테셀레이션", "같은 모양은 틈없이 채울 수 있어요."),
        ("3", "Nesting Problem", "모양이 모두 다르면 최적화 문제가 돼요."),
        ("4", "NFP", "두 모양이 겹치는 상대 위치를 표시해요."),
        ("5", "민코프스키 합", "NFP의 충돌 영역을 벡터 합으로 만들어요."),
        ("6", "바다유리 키링", "추천 배치대로 놓고 레진으로 완성해요.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("오늘의 수학 여행")
                .font(.title2.weight(.black))
                .foregroundStyle(SeaGlassTheme.ink)
            ForEach(steps.indices, id: \.self) { index in
                let step = steps[index]
                HStack(alignment: .top, spacing: 13) {
                    Text(step.0)
                        .font(.headline.weight(.black))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(SeaGlassTheme.ocean, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.1).font(.headline.weight(.bold))
                        Text(step.2)
                            .font(.subheadline)
                            .foregroundStyle(SeaGlassTheme.mutedInk)
                    }
                }
            }
        }
        .boothCard(padding: 26)
    }
}

private struct CaptureScreen: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                eyebrow: "1 · 책상 위에서 바로 측정",
                title: "바다유리를 책상 위에 펼쳐 주세요",
                detail: "색이 있는 바다유리를 서로 2 cm 이상 떨어뜨리세요. 스캔을 시작하면 화면의 화살표를 따라 iPad를 네 방향으로 3~5 cm씩 움직여 주세요.",
                onBack: model.startOver
            )

            ZStack {
                Group {
                    if let lidar = model.captureService as? ARKitCaptureService {
                        ARCameraPreview(service: lidar)
                    } else {
                        DemoCapturePreview()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))

                DeskScanningOverlay(
                    reduceMotion: model.configuration.reduceMotion,
                    isWorking: model.isWorking
                )
                .padding(50)

                if model.isWorking,
                   let lidar = model.captureService as? ARKitCaptureService {
                    MultiViewMotionGuide(
                        service: lidar,
                        reduceMotion: model.configuration.reduceMotion
                    )
                    .padding(.horizontal, 90)
                    .padding(.vertical, 72)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                }

                VStack {
                    HStack {
                        DemoModeBadge(title: model.captureService.sourceName)
                        Spacer()
                        Label("매트 불필요 · 서로 닿지 않게", systemImage: "arrow.left.and.right")
                            .font(.subheadline.weight(.bold))
                            .padding(10)
                            .background(.white.opacity(0.88), in: Capsule())
                    }
                    Spacer()
                    Text("손을 치우고 모든 바다유리가 파란 측정 영역 안에 보이게 해 주세요")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.48), in: Capsule())
                }
                .padding(22)
            }
            .frame(maxHeight: .infinity)
            .animation(
                model.configuration.reduceMotion
                    ? nil
                    : .spring(response: 0.38, dampingFraction: 0.84),
                value: model.isWorking
            )

            HStack(spacing: 16) {
                Label("RGB AI: 색유리 윤곽", systemImage: "brain.head.profile")
                Label("LiDAR: 평면·미터 축척", systemImage: "sensor.tag.radiowaves.forward")
                Label("ARKit: 다중 시점 정합", systemImage: "move.3d")
                Spacer()
                if model.isWorking { ProgressView().controlSize(.large) }
                Button {
                    Task { await model.capture() }
                } label: {
                    let isAnalyzing = (model.captureService as? ARKitCaptureService)?.isAnalyzingScan == true
                    Label(
                        isAnalyzing ? "윤곽·치수 분석 중…" : (model.isWorking ? "다중 시점 스캔 중…" : "다중 시점 스캔 시작"),
                        systemImage: isAnalyzing ? "waveform.path.ecg" : "viewfinder"
                    )
                }
                .buttonStyle(PrimaryActionButtonStyle())
                .disabled(model.isWorking)
            }
            .font(.subheadline.weight(.semibold))
        }
        .onDisappear {
            (model.captureService as? ARKitCaptureService)?.pause()
        }
    }
}

private struct DemoCapturePreview: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [SeaGlassTheme.sand, .white], startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(0..<7, id: \.self) { index in
                let colors = SeaGlassColorToken.allCases
                Capsule()
                    .fill(colors[index % colors.count].swiftUIColor.opacity(0.78))
                    .frame(width: CGFloat(62 + (index * 13) % 34), height: CGFloat(48 + (index * 17) % 30))
                    .rotationEffect(.degrees(Double(index * 31)))
                    .offset(x: CGFloat((index % 4) * 130 - 190), y: CGFloat((index / 4) * 150 - 65))
            }
            VStack {
                Image(systemName: "play.rectangle.on.rectangle.fill")
                    .font(.system(size: 52))
                Text("데모 윤곽을 불러옵니다")
                    .font(.title3.weight(.bold))
            }
            .foregroundStyle(SeaGlassTheme.oceanDark)
        }
    }
}

private struct DeskScanningOverlay: View {
    let reduceMotion: Bool
    let isWorking: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let time = context.date.timeIntervalSinceReferenceDate
                let phase = reduceMotion ? 0.5 : (sin(time * (isWorking ? 2.4 : 1.15)) + 1) / 2
                let scanY = 18 + CGFloat(phase) * max(1, proxy.size.height - 36)

                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(
                            .white.opacity(0.58),
                            style: StrokeStyle(lineWidth: 1.5, dash: [10, 9])
                        )

                    ScanCornerMarks()
                        .stroke(
                            Color.white,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                        )
                        .shadow(color: SeaGlassTheme.electricBlue.opacity(0.72), radius: 8)

                    LinearGradient(
                        colors: [.clear, SeaGlassTheme.electricBlue.opacity(0.22), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: isWorking ? 5 : 3)
                        .offset(y: scanY)
                        .shadow(color: .white.opacity(0.9), radius: 5)

                    if isWorking {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(SeaGlassTheme.electricBlue.opacity(0.22), lineWidth: 10)
                            .scaleEffect(0.985 + CGFloat(phase) * 0.015)
                            .opacity(0.35 + phase * 0.35)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ScanCornerMarks: Shape {
    func path(in rect: CGRect) -> Path {
        let length = min(42, min(rect.width, rect.height) * 0.10)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
        path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - length))
        return path
    }
}

private struct MultiViewMotionGuide: View {
    @ObservedObject var service: ARKitCaptureService
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let time = context.date.timeIntervalSinceReferenceDate
                let pulse = reduceMotion ? 0.5 : (sin(time * 3.4) + 1) / 2
                let vector = service.scanMotionCue.guideVector
                let travel = CGFloat(14 + pulse * 18)
                let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)

                ZStack {
                    Ellipse()
                        .stroke(
                            Color.white.opacity(0.46),
                            style: StrokeStyle(lineWidth: 2, dash: [8, 8])
                        )
                        .frame(width: 250, height: 138)

                    Image(systemName: "ipad.landscape")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.white)
                        .shadow(color: SeaGlassTheme.electricBlue.opacity(0.85), radius: 10)
                        .offset(
                            x: vector.x * CGFloat(pulse) * 7,
                            y: vector.y * CGFloat(pulse) * 7
                        )
                        .position(center)

                    Image(systemName: service.scanMotionCue.guideSymbol)
                        .font(.system(size: 42, weight: .black))
                        .foregroundStyle(.white, SeaGlassTheme.electricBlue)
                        .scaleEffect(reduceMotion ? 1 : 0.92 + CGFloat(pulse) * 0.14)
                        .offset(
                            x: vector.x * travel,
                            y: vector.y * travel
                        )
                        .position(
                            x: center.x + vector.x * 145,
                            y: center.y + vector.y * 92
                        )

                    VStack(spacing: 7) {
                        Text(service.scanGuidance)
                            .font(.headline.weight(.black))
                            .multilineTextAlignment(.center)
                        Text("바다유리는 계속 중앙에 · iPad는 책상과 거의 평행하게")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                        Text("권장 높이 30~90 cm · 기울기 약 25° 이내")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.68))
                        ProgressView(value: service.scanProgress)
                            .tint(.white)
                            .frame(width: 250)
                        HStack(spacing: 6) {
                            ForEach(0..<5, id: \.self) { index in
                                Circle()
                                    .fill(
                                        index < service.acceptedViewCount
                                            ? SeaGlassTheme.electricBlue
                                            : Color.white.opacity(0.25)
                                    )
                                    .frame(width: 7, height: 7)
                            }
                            Text(service.isAnalyzingScan ? "촬영 완료 · 분석 중" : "확보한 시점 \(service.acceptedViewCount)/5")
                        }
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(.white.opacity(0.16), lineWidth: 1)
                    }
                    .position(x: center.x, y: proxy.size.height - 72)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(service.scanGuidance)
    }
}

private extension ScanMotionCue {
    var guideSymbol: String {
        switch self {
        case .settle: "scope"
        case .left: "arrow.left.circle.fill"
        case .right: "arrow.right.circle.fill"
        case .away: "arrow.up.circle.fill"
        case .toward: "arrow.down.circle.fill"
        case .raise: "arrow.up.circle.fill"
        case .lower: "arrow.down.circle.fill"
        case .level: "gyroscope"
        case .hold: "checkmark.circle.fill"
        }
    }

    var guideVector: CGPoint {
        switch self {
        case .settle, .level, .hold: CGPoint(x: 0, y: 0)
        case .left: CGPoint(x: -1, y: 0)
        case .right: CGPoint(x: 1, y: 0)
        case .away, .raise: CGPoint(x: 0, y: -1)
        case .toward, .lower: CGPoint(x: 0, y: 1)
        }
    }
}

private struct ReviewScreen: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(
                eyebrow: "2 · 윤곽 확인",
                title: "인식한 바다유리를 확인해 주세요",
                detail: model.recognitionDraft?.sourceDescription ?? "측정 결과",
                onBack: model.retake
            )

            HStack(alignment: .top, spacing: 22) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                        ForEach(model.recognitionDraft?.pieces ?? []) { piece in
                            PieceReviewCard(piece: piece) { model.togglePiece(piece.id) }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 16) {
                    Text("측정 요약")
                        .font(.title2.weight(.black))
                    MetricChip(icon: "square.on.square", title: "찾은 조각", value: "\(model.recognitionDraft?.pieces.count ?? 0)개")
                    MetricChip(icon: "hand.tap", title: "선택한 조각", value: "\(model.includedPieces.count)개")
                    MetricChip(
                        icon: "circle.dashed",
                        title: "원형 티코스터",
                        value: "지름 \(Int(min(model.configuration.frameSize.width, model.configuration.frameSize.height))) mm"
                    )
                    Divider()
                    if model.hasSelectedPieces {
                        Label(
                            "선택한 \(model.includedPieces.count)개를 모두 배치합니다.",
                            systemImage: "checkmark.seal.fill"
                        )
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SeaGlassTheme.oceanDark)
                    } else {
                        Label("배치에 사용할 바다유리를 눌러 선택해 주세요.", systemImage: "hand.tap.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(SeaGlassTheme.warning)
                    }
                    Text("원하는 조각만 선택할 수 있습니다. 계산을 시작하면 선택한 조각 전체를 NFP와 민코프스키 합 기반 충돌 검사에 사용합니다.")
                        .font(.footnote)
                        .foregroundStyle(SeaGlassTheme.mutedInk)
                    HStack(spacing: 10) {
                        Button("모두 선택") { model.setAllPiecesIncluded(true) }
                            .buttonStyle(.bordered)
                        Button("선택 해제") { model.setAllPiecesIncluded(false) }
                            .buttonStyle(.bordered)
                    }
                    .tint(SeaGlassTheme.ocean)
                    Spacer()
                    Button(action: model.startSolving) {
                        Label("선택한 \(model.includedPieces.count)개 배치 계산", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryActionButtonStyle())
                    .disabled(!model.hasSelectedPieces)
                    Button(action: model.retake) {
                        Label("다시 촬영", systemImage: "camera.rotate")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .frame(width: 310)
                .boothCard()
            }
            .frame(maxHeight: .infinity)
        }
        .sensoryFeedback(.selection, trigger: model.includedPieces.count)
    }
}

private struct PieceReviewCard: View {
    let piece: RecognizedSeaGlass
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var isPresented = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                SeaGlassPieceView(piece: piece, label: piece.label.components(separatedBy: " ").last)
                    .frame(width: 76, height: 68)
                    .opacity(piece.isIncluded ? 1 : 0.35)
                VStack(alignment: .leading, spacing: 5) {
                    Text(piece.label).font(.headline.weight(.bold))
                    Text("\(piece.size.width, specifier: "%.1f") × \(piece.size.height, specifier: "%.1f") mm")
                        .font(.subheadline.monospacedDigit())
                    Text("측정 재현성 \(Int(piece.confidence * 100))%")
                        .font(.caption)
                        .foregroundStyle(SeaGlassTheme.mutedInk)
                }
                Spacer()
                Image(systemName: piece.isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(piece.isIncluded ? SeaGlassTheme.ocean : SeaGlassTheme.mutedInk)
            }
            .foregroundStyle(SeaGlassTheme.ink)
            .padding(14)
            .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(
                        piece.isIncluded ? SeaGlassTheme.ocean.opacity(0.42) : SeaGlassTheme.line,
                        lineWidth: piece.isIncluded ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
        .scaleEffect(piece.isIncluded ? 1 : 0.985)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: piece.isIncluded)
        .opacity(isPresented ? 1 : 0)
        .offset(y: isPresented ? 0 : 12)
        .onAppear {
            guard !accessibilityReduceMotion else {
                isPresented = true
                return
            }
            withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
                isPresented = true
            }
        }
        .accessibilityLabel("\(piece.label), \(piece.isIncluded ? "포함" : "제외")")
    }
}

private struct AlgorithmPulseView: View {
    let progress: Double
    let reduceMotion: Bool

    private let labels = ["NFP", "A ⊕ (−B)", "배치 검증"]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let pulse = reduceMotion ? 0.0 : (sin(time * 3.2) + 1) / 2
            let activeIndex = min(labels.count - 1, Int(progress * Double(labels.count)))

            HStack(spacing: 8) {
                ForEach(labels.indices, id: \.self) { index in
                    Text(labels[index])
                        .font(.caption.weight(.bold))
                        .foregroundStyle(index <= activeIndex ? .white : SeaGlassTheme.mutedInk)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(
                            index <= activeIndex
                                ? SeaGlassTheme.ocean
                                : SeaGlassTheme.sand,
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .scaleEffect(index == activeIndex ? 1 + CGFloat(pulse) * 0.025 : 1)

                    if index < labels.count - 1 {
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(SeaGlassTheme.ocean.opacity(0.55))
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("NFP, 민코프스키 합, 배치 검증 진행 단계")
    }
}

private struct SolvingScreen: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        let snapshot = model.currentSnapshot ?? .preparing(
            candidateLimit: model.configuration.candidateBudget.evaluationLimit(for: model.includedPieces.count)
        )

        VStack(spacing: 18) {
            ScreenHeader(
                eyebrow: "3 · NFP와 민코프스키 합",
                title: snapshot.statusTitle,
                detail: snapshot.statusDetail
            )

            HStack(spacing: 22) {
                NestingBoardView(
                    pieces: model.includedPieces,
                    placements: snapshot.placements,
                    frameSize: model.configuration.frameSize,
                    edgeMargin: model.configuration.edgeMargin,
                    reduceMotion: model.configuration.reduceMotion
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 18) {
                    Text("실제 탐색 진행")
                        .font(.title2.weight(.black))
                    AlgorithmPulseView(
                        progress: snapshot.progress,
                        reduceMotion: model.configuration.reduceMotion
                    )
                    ProgressView(value: snapshot.progress)
                        .tint(SeaGlassTheme.ocean)
                        .scaleEffect(x: 1, y: 2, anchor: .center)
                    Text("후보 \(snapshot.candidateIndex.formatted()) / \(snapshot.candidateLimit.formatted())")
                        .font(.title3.monospacedDigit().weight(.bold))
                    MetricChip(icon: "checkmark.seal", title: "현재 배치", value: "\(snapshot.placements.count)/\(model.includedPieces.count)개")

                    Divider()
                    Label("NFP = A ⊕ (−B)", systemImage: "point.3.filled.connected.trianglepath.dotted")
                        .font(.title3.weight(.black))
                        .foregroundStyle(SeaGlassTheme.oceanDark)
                    Text("한 도형과 원점 대칭한 다른 도형의 민코프스키 합을 만들면, 두 도형이 겹치는 상대 위치의 영역을 알 수 있어요.")
                        .font(.body)
                        .foregroundStyle(SeaGlassTheme.mutedInk)
                    Text("화면에는 알고리즘이 실제로 평가한 대표 후보와 현재 최고안만 표시합니다.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SeaGlassTheme.warning)
                    Spacer()
                    Button(role: .cancel, action: model.cancelSolving) {
                        Label("계산 취소", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .frame(width: 330)
                .boothCard()
            }
        }
    }
}

private struct ResultScreen: View {
    @ObservedObject var model: ExperienceModel

    var body: some View {
        let recommendation = model.recommendation
        let placements = recommendation?.placements ?? []

        VStack(spacing: 18) {
            ScreenHeader(
                eyebrow: "4 · 결과",
                title: "선택한 \(model.includedPieces.count)개를 모두 사용한 추천 배치",
                detail: recommendation?.explanation ?? "추천 배치를 준비했습니다."
            )

            HStack(spacing: 22) {
                NestingBoardView(
                    pieces: model.includedPieces,
                    placements: placements,
                    frameSize: model.configuration.frameSize,
                    edgeMargin: model.configuration.edgeMargin,
                    showsSequenceNumbers: true,
                    reduceMotion: model.configuration.reduceMotion
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("배치 결과")
                            .font(.title2.weight(.black))
                        MetricChip(
                            icon: "square.grid.3x3.fill",
                            title: "배치된 조각",
                            value: "\(recommendation?.placements.count ?? 0)/\(model.includedPieces.count)개"
                        )
                        MetricChip(
                            icon: "point.3.connected.trianglepath.dotted",
                            title: "비교한 후보",
                            value: (recommendation?.exploredCandidates ?? 0).formatted()
                        )
                        MetricChip(
                            icon: "percent",
                            title: "배치 윤곽 면적 비율",
                            value: (recommendation?.fillRatio ?? 0).formatted(.percent.precision(.fractionLength(1)))
                        )
                        MetricChip(
                            icon: "timer",
                            title: "계산 시간",
                            value: String(format: "%.2f초", recommendation?.elapsedSeconds ?? 0)
                        )

                        Divider()
                        Text("놓는 순서")
                            .font(.headline.weight(.black))
                        ForEach(placements.indices, id: \.self) { index in
                            let placement = placements[index]
                            HStack {
                                Text("\(index + 1)")
                                    .font(.headline.weight(.black))
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 30)
                                    .background(SeaGlassTheme.ocean, in: Circle())
                                Text(model.includedPieces.first(where: { $0.id == placement.pieceID })?.label ?? "바다유리")
                                Spacer()
                                Text("\(Int(placement.rotationDegrees))°")
                                    .monospacedDigit()
                            }
                        }

                        Divider()
                        Text("배치도를 보고 바다유리를 놓은 뒤, UV 레진 작업은 진행요원의 안내를 따라 주세요.")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(SeaGlassTheme.mutedInk)

                        Button(action: model.startOver) {
                            Label("메인 화면으로 가기", systemImage: "house.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryActionButtonStyle())
                        Button(action: model.returnToReview) {
                            Label("조각 선택으로 돌아가기", systemImage: "chevron.backward")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SecondaryActionButtonStyle())
                    }
                    .boothCard()
                }
                .frame(width: 340)
            }
        }
    }
}

private struct SettingsScreen: View {
    @ObservedObject var model: ExperienceModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                BlueAmbientBackground(reduceMotion: model.configuration.reduceMotion)

                ScrollView {
                    VStack(spacing: 20) {
                        HStack(spacing: 16) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                                .background(SeaGlassTheme.ocean, in: RoundedRectangle(cornerRadius: 17))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("운영 설정")
                                    .font(.largeTitle.weight(.black))
                                    .foregroundStyle(SeaGlassTheme.ink)
                                Text("틀과 탐색 방식만 정합니다. 바다유리는 촬영 후 체험자가 직접 선택합니다.")
                                    .foregroundStyle(SeaGlassTheme.mutedInk)
                            }
                            Spacer()
                            Button("완료") { dismiss() }
                                .buttonStyle(PrimaryActionButtonStyle())
                        }

                        HStack(alignment: .top, spacing: 18) {
                            SettingsPanel(
                                icon: "circle.dashed",
                                title: "원형 티코스터",
                                detail: "실제 제작 틀의 안쪽 치수를 기준으로 설정하세요."
                            ) {
                                SettingsStepperRow(
                                    title: "지름",
                                    value: "\(Int(min(model.configuration.frameSize.width, model.configuration.frameSize.height))) mm",
                                    binding: diameter,
                                    range: 50...200,
                                    step: 5
                                )
                                SettingsStepperRow(
                                    title: "가장자리 여백",
                                    value: String(format: "%.1f mm", model.configuration.edgeMargin),
                                    binding: edgeMargin,
                                    range: 0...12,
                                    step: 0.5
                                )
                                SettingsStepperRow(
                                    title: "조각 사이 간격",
                                    value: String(format: "%.1f mm", model.configuration.pieceGap),
                                    binding: pieceGap,
                                    range: 0...8,
                                    step: 0.5
                                )
                            }

                            SettingsPanel(
                                icon: "point.3.filled.connected.trianglepath.dotted",
                                title: "NFP 탐색",
                                detail: "선택한 조각 수에 맞춰 후보 수가 자동으로 늘어납니다."
                            ) {
                                SettingsToggleRow(
                                    title: "회전 허용",
                                    detail: "여러 각도를 비교해 더 촘촘한 배치를 찾습니다.",
                                    isOn: allowsRotation
                                )
                                Picker("후보 탐색량", selection: candidateBudget) {
                                    ForEach(CandidateBudget.allCases) { budget in
                                        Text(budget.title).tag(budget)
                                    }
                                }
                                .pickerStyle(.segmented)
                                Text(model.configuration.candidateBudget.detail)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(SeaGlassTheme.oceanDark)
                                SettingsToggleRow(
                                    title: "동작 줄이기",
                                    detail: "배경과 화면 전환 애니메이션을 최소화합니다.",
                                    isOn: reduceMotion
                                )
                            }
                        }

                        SettingsPanel(
                            icon: "lock.shield.fill",
                            title: "측정·개인정보·계산 원칙",
                            detail: "정확성과 체험자 개인정보를 함께 지킵니다."
                        ) {
                            Label("AI는 색이 있는 투명·반투명·불투명 바다유리의 RGB 윤곽만 분리합니다.", systemImage: "camera.metering.matrix")
                            Label("LiDAR 깊이·confidence map·카메라 내부 파라미터로 책상 평면과 실제 단위를 복원합니다.", systemImage: "sensor.tag.radiowaves.forward")
                            Label("사진과 측정값은 기기 안에서만 처리하며 외부 서버로 보내지 않습니다.", systemImage: "iphone.and.arrow.forward")
                            Label("배치 충돌 판정은 AI가 아니라 NFP와 민코프스키 합으로 수행합니다.", systemImage: "function")
                        }

                        HStack {
                            Button(role: .destructive) {
                                model.configuration = .default
                            } label: {
                                Label("기본값으로 되돌리기", systemImage: "arrow.counterclockwise")
                            }
                            .buttonStyle(SecondaryActionButtonStyle())
                            Spacer()
                            Text("바다유리 개수는 촬영 뒤 선택 화면에서 결정합니다.")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(SeaGlassTheme.mutedInk)
                        }
                    }
                    .padding(28)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var diameter: Binding<Double> {
        Binding(
            get: { min(model.configuration.frameSize.width, model.configuration.frameSize.height) },
            set: {
                model.configuration.frameSize = MillimeterSize(width: $0, height: $0)
            }
        )
    }
    private var edgeMargin: Binding<Double> {
        Binding(get: { model.configuration.edgeMargin }, set: { model.configuration.edgeMargin = $0 })
    }
    private var pieceGap: Binding<Double> {
        Binding(get: { model.configuration.pieceGap }, set: { model.configuration.pieceGap = $0 })
    }
    private var allowsRotation: Binding<Bool> {
        Binding(get: { model.configuration.allowsRotation }, set: { model.configuration.allowsRotation = $0 })
    }
    private var candidateBudget: Binding<CandidateBudget> {
        Binding(get: { model.configuration.candidateBudget }, set: { model.configuration.candidateBudget = $0 })
    }
    private var reduceMotion: Binding<Bool> {
        Binding(get: { model.configuration.reduceMotion }, set: { model.configuration.reduceMotion = $0 })
    }
}

private struct SettingsPanel<Content: View>: View {
    let icon: String
    let title: String
    let detail: String
    let content: Content

    init(
        icon: String,
        title: String,
        detail: String,
        @ViewBuilder content: () -> Content
    ) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(SeaGlassTheme.ocean)
                    .frame(width: 42, height: 42)
                    .background(SeaGlassTheme.mint.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.black))
                        .foregroundStyle(SeaGlassTheme.ink)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(SeaGlassTheme.mutedInk)
                }
            }
            Divider()
            content
                .font(.subheadline)
                .foregroundStyle(SeaGlassTheme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .boothCard(padding: 20)
    }
}

private struct SettingsStepperRow: View {
    let title: String
    let value: String
    @Binding var binding: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        Stepper(value: $binding, in: range, step: step) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(value)
                    .font(.body.monospacedDigit().weight(.bold))
                    .foregroundStyle(SeaGlassTheme.oceanDark)
            }
        }
        .tint(SeaGlassTheme.ocean)
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(SeaGlassTheme.mutedInk)
            }
        }
        .tint(SeaGlassTheme.ocean)
    }
}
