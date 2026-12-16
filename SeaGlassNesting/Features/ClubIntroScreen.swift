import AVKit
import SwiftUI

struct ClubIntroScreen: View {
    @ObservedObject var model: ExperienceModel

    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var progress = 0.0
    @State private var hasAdvanced = false
    @State private var isVideoUnavailable = false

    private let duration = 6.67

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                ClubBrandMark(compact: true)
                Spacer()
                Label("체험 준비 중", systemImage: "sparkles.tv.fill")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(SeaGlassTheme.oceanDark)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(SeaGlassTheme.mint.opacity(0.86), in: Capsule())
            }

            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(.white)
                    .shadow(color: SeaGlassTheme.ocean.opacity(0.12), radius: 24, y: 10)

                if let player {
                    VideoPlayer(player: player)
                        .allowsHitTesting(false)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .accessibilityLabel("수학체험부 로고 인트로 영상")
                } else if isVideoUnavailable {
                    VStack(spacing: 18) {
                        Image("ClubLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 280, maxHeight: 280)
                        Text("수학체험부 체험을 준비하고 있어요")
                            .font(.title2.weight(.black))
                            .foregroundStyle(SeaGlassTheme.ink)
                    }
                    .transition(.opacity)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(SeaGlassTheme.ocean)
                        .accessibilityLabel("인트로 영상 준비 중")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))

            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("수학체험부 인트로")
                        .font(.headline.weight(.black))
                        .foregroundStyle(SeaGlassTheme.ink)
                    ProgressView(value: progress, total: 1)
                        .tint(SeaGlassTheme.ocean)
                        .frame(maxWidth: 460)
                        .accessibilityLabel("인트로 재생 진행률")
                        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
                }

                Spacer()

                Button {
                    advanceToCapture()
                } label: {
                    Label("건너뛰고 시작", systemImage: "forward.end.fill")
                }
                .buttonStyle(SecondaryActionButtonStyle())
            }
        }
        .onAppear(perform: startPlayback)
        .onDisappear(perform: stopPlayback)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard
                let endedItem = notification.object as? AVPlayerItem,
                endedItem === player?.currentItem
            else { return }
            advanceToCapture()
        }
    }

    private func startPlayback() {
        guard player == nil, !hasAdvanced else { return }
        guard let url = Bundle.main.url(forResource: "ClubIntro", withExtension: "mp4") else {
            isVideoUnavailable = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                advanceToCapture()
            }
            return
        }

        let introPlayer = AVPlayer(url: url)
        introPlayer.actionAtItemEnd = .pause
        player = introPlayer
        timeObserver = introPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 24.0, preferredTimescale: 600),
            queue: .main
        ) { time in
            let seconds = time.seconds.isFinite ? time.seconds : 0
            progress = min(max(seconds / duration, 0), 1)
        }
        introPlayer.play()
    }

    private func stopPlayback() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player?.pause()
    }

    private func advanceToCapture() {
        guard !hasAdvanced else { return }
        hasAdvanced = true
        progress = 1
        stopPlayback()
        model.finishIntro()
    }
}
