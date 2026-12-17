import AVFoundation
import SwiftUI
import UIKit

/// A control-free, edge-to-edge intro. The experience advances only after the
/// actual AVPlayerItem posts its end notification; there is deliberately no
/// timer, title, progress indicator, or skip affordance.
struct ClubIntroScreen: View {
    @ObservedObject var model: ExperienceModel

    @State private var player: AVPlayer?
    @State private var hasAdvanced = false
    @State private var isVideoUnavailable = false

    var body: some View {
        ZStack {
            Color.white
                .ignoresSafeArea()

            if let player {
                ControlFreeVideoPlayer(player: player)
                    .ignoresSafeArea()
                    .accessibilityLabel("수학체험부 인트로 영상")
            } else if isVideoUnavailable {
                Image("ClubLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 360, maxHeight: 360)
                    .accessibilityLabel("수학체험부 로고")
            }
        }
        .contentShape(Rectangle())
        .allowsHitTesting(false)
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
            // A missing packaged resource must not trap a booth session forever.
            // This is a fault fallback, not a user-visible skip function.
            isVideoUnavailable = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                advanceToCapture()
            }
            return
        }

        let item = AVPlayerItem(url: url)
        let introPlayer = AVPlayer(playerItem: item)
        introPlayer.actionAtItemEnd = .pause
        introPlayer.isMuted = false
        player = introPlayer
        introPlayer.play()
    }

    private func stopPlayback() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func advanceToCapture() {
        guard !hasAdvanced else { return }
        hasAdvanced = true
        stopPlayback()
        model.finishIntro()
    }
}

private struct ControlFreeVideoPlayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerSurfaceView {
        let view = PlayerSurfaceView()
        view.backgroundColor = .white
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerSurfaceView, context: Context) {
        uiView.playerLayer.player = player
    }
}

private final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        guard let layer = layer as? AVPlayerLayer else {
            preconditionFailure("PlayerSurfaceView must be backed by AVPlayerLayer")
        }
        return layer
    }
}
