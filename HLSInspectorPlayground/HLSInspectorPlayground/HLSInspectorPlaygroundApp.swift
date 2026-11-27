import AVKit
import HLSInspector
import SwiftUI

@main
struct HLSInspectorPlaygroundApp: App {
    init() { HLSInspector.start() }

    var body: some Scene {
        WindowGroup { PlayerScreen() }
    }
}

struct PlayerScreen: View {
    // Apple's public HLS sample stream.
    @State private var text = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
    @State private var player = AVPlayer()

    var body: some View {
        VStack(spacing: 16) {
            VideoPlayer(player: player)
                .aspectRatio(16 / 9, contentMode: .fit)
            HStack {
                TextField("HLS URL (.m3u8)", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(play)
                Button("Play", action: play)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal)
            Text("Dashboard: http://localhost:8765/__inspector/ui")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer()
        }
        .onAppear(perform: play)
    }

    private func play() {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        player.replaceCurrentItem(with: AVPlayerItem(url: HLSInspector.shared.wrap(url)))
        player.play()
    }
}
