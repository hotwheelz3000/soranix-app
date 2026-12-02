import SwiftUI

/// The main player window: LCD time and visualizer, scrolling title, seek, volume,
/// transport and shuffle/repeat.
struct PlayerPanel: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @AppStorage("showRemaining") private var showRemaining = false
    @AppStorage("visMode") private var visMode = 0
    @State private var scrub: Double?
    @State private var importing = false

    var body: some View {
        ClassicWindow(title: "Soranix") {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    lcdBox
                    VStack(alignment: .leading, spacing: 6) {
                        Marquee(text: marqueeText)
                            .frame(height: 20)
                            .lcd()
                        infoRow
                        volumeRow
                    }
                }
                seekBar
                transport
            }
            .padding(8)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .folder],
                      allowsMultipleSelection: true) { result in
            if case let .success(urls) = result {
                Task { await library.importItems(urls) }
            }
        }
    }

    private var marqueeText: String {
        guard let t = player.current else { return "SORANIX  ***  TAP EJECT TO ADD MUSIC" }
        let n = player.index + 1
        return "\(n). \(t.artist) - \(t.title) (\(formatTime(t.duration)))"
    }

    private var lcdBox: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                stateGlyph.frame(width: 12, height: 12)
                Text(timeText)
                    .font(Skin.mono(26, .bold))
                    .foregroundStyle(Skin.green)
                    .shadow(color: Skin.green.opacity(0.5), radius: 2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .onTapGesture { showRemaining.toggle() }
            }
            VisualizerCanvas(visuals: player.visuals, mode: visMode)
                .frame(height: 30)
                .contentShape(Rectangle())
                .onTapGesture { visMode = (visMode + 1) % 3 }
        }
        .padding(6)
        .frame(width: 128, height: 82)
        .lcd()
    }

    private var timeText: String {
        let pos = scrub ?? player.position
        if showRemaining { return "-" + formatTime(max(0, player.duration - pos)) }
        return formatTime(pos)
    }

    @ViewBuilder private var stateGlyph: some View {
        if player.isPlaying {
            Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(Skin.green)
        } else if player.current != nil && player.position > 0 {
            Image(systemName: "pause.fill").font(.system(size: 11)).foregroundStyle(Skin.green)
        } else {
            Image(systemName: "stop.fill").font(.system(size: 9)).foregroundStyle(Skin.green)
        }
    }

    private var infoRow: some View {
        let info = player.fileInfo
        return HStack(spacing: 4) {
            smallLCD(info.map { "\($0.kbps)" } ?? "")
            Text("KBPS").font(.system(size: 8, weight: .bold)).foregroundStyle(Skin.label)
            smallLCD(info.map { "\($0.kHz)" } ?? "")
            Text("KHZ").font(.system(size: 8, weight: .bold)).foregroundStyle(Skin.label)
            Spacer(minLength: 2)
            Text("MONO").font(.system(size: 8, weight: .bold))
                .foregroundStyle(info?.channels == 1 ? Skin.green : Color(hex: 0x6A6C82))
            Text("STEREO").font(.system(size: 8, weight: .bold))
                .foregroundStyle((info?.channels ?? 0) > 1 ? Skin.green : Color(hex: 0x6A6C82))
        }
    }

    private func smallLCD(_ s: String) -> some View {
        Text(s)
            .font(Skin.mono(10))
            .foregroundStyle(Skin.green)
            .frame(width: 30, height: 16, alignment: .trailing)
            .padding(.trailing, 2)
            .lcd()
    }

    private var volumeRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(Skin.label)
            ClassicSlider(value: Binding(get: { Double(player.volume) }, set: { player.volume = Float($0) }),
                          range: 0...1)
                .frame(height: 22)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(Skin.label)
        }
    }

    private var seekBar: some View {
        ClassicSlider(
            value: Binding(get: { scrub ?? player.position }, set: { scrub = $0 }),
            range: 0...max(1, player.duration),
            onEnd: { v in
                player.seek(to: v)
                scrub = nil
            })
            .frame(height: 22)
            .disabled(player.current == nil)
    }

    private var transport: some View {
        HStack(spacing: 4) {
            Group {
                Button { player.previous() } label: { Image(systemName: "backward.end.fill") }
                Button { player.resume() } label: { Image(systemName: "play.fill") }
                Button { player.pause() } label: { Image(systemName: "pause.fill") }
                Button { player.stop() } label: { Image(systemName: "stop.fill") }
                Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                Button { importing = true } label: { Image(systemName: "eject.fill") }
            }
            .buttonStyle(.classic)
            Spacer(minLength: 6)
            Button("SHUF") { player.toggleShuffle() }
                .buttonStyle(.classic(lit: player.shuffle))
            Button(player.repeatMode == .one ? "REP 1" : "REP") { player.cycleRepeat() }
                .buttonStyle(.classic(lit: player.repeatMode != .off))
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }
}

/// Scrolling song title in the LCD font.
struct Marquee: View {
    let text: String
    private let fontSize: CGFloat = 12

    var body: some View {
        GeometryReader { g in
            let charW = fontSize * 0.6
            let textW = CGFloat(text.count) * charW
            let gap: CGFloat = 40
            if textW <= g.size.width - 6 {
                label.padding(.leading, 3).frame(maxHeight: .infinity)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    let off = CGFloat(t * 28).truncatingRemainder(dividingBy: textW + gap)
                    HStack(spacing: gap) { label; label }
                        .fixedSize()
                        .offset(x: 3 - off)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
        }
        .clipped()
    }

    private var label: some View {
        Text(text)
            .font(Skin.mono(fontSize))
            .foregroundStyle(Skin.green)
            .lineLimit(1)
            .fixedSize()
    }
}
