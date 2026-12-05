import SwiftUI

struct EQView: View {
    @EnvironmentObject private var player: Player

    static let presets: [(String, [Float])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Rock", [4, 3, -2, -3, -1, 2, 4, 5, 5, 5]),
        ("Pop", [-1, 2, 4, 5, 4, 0, -1, -1, -1, -1]),
        ("Hip-Hop", [5, 4, 1, 3, -1, -1, 1, -1, 2, 3]),
        ("Dance", [6, 5, 2, 0, 0, -3, -4, -4, 0, 0]),
        ("Full Bass", [7, 6, 5, 3, 1, -1, -3, -4, -4, -4]),
        ("Full Treble", [-3, -3, -3, -1, 1, 4, 7, 8, 8, 9]),
        ("Vocal", [-2, -1, 0, 3, 5, 5, 3, 1, 0, -1]),
        ("Classical", [0, 0, 0, 0, 0, 0, -4, -4, -4, -6]),
        ("Laptop Speakers", [3, 6, 3, -2, -1, 1, 3, 6, 8, 9]),
    ]

    var body: some View {
        ClassicWindow(title: "Soranix Equalizer") {
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button("ON") { player.eqOn.toggle() }.buttonStyle(.classic(lit: player.eqOn))
                    Spacer()
                    Menu {
                        ForEach(Self.presets.indices, id: \.self) { i in
                            Button(Self.presets[i].0) {
                                player.eqGains = Self.presets[i].1
                                player.preamp = 0
                            }
                        }
                    } label: {
                        Text("PRESETS")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.classic)
                    Button("RESET") {
                        player.eqGains = Array(repeating: 0, count: 10)
                        player.preamp = 0
                    }
                    .buttonStyle(.classic)
                }
                curve
                    .frame(height: 44)
                    .lcd()
                HStack(alignment: .bottom, spacing: 2) {
                    band(label: "PRE", value: Binding(get: { Double(player.preamp) }, set: { player.preamp = Float($0) }))
                    Rectangle().fill(Skin.lo).frame(width: 1).padding(.vertical, 10)
                    ForEach(0..<10, id: \.self) { i in
                        band(label: Player.eqLabels[i],
                             value: Binding(get: { Double(player.eqGains[i]) }, set: { player.eqGains[i] = Float($0) }))
                    }
                }
                .frame(maxHeight: 260)
                HStack {
                    Text("+12 dB")
                    Spacer()
                    Text("Works in the background too")
                    Spacer()
                    Text("-12 dB")
                }
                .font(Skin.mono(9))
                .foregroundStyle(Skin.label)
                Spacer(minLength: 0)
            }
            .padding(8)
            .opacity(player.eqOn ? 1 : 0.6)
        }
    }

    private func band(label: String, value: Binding<Double>) -> some View {
        VStack(spacing: 4) {
            ClassicSlider(value: value, range: -12...12, vertical: true)
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Skin.label)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .onTapGesture(count: 2) { value.wrappedValue = 0 }
    }

    /// The EQ curve, like the little graph above Winamp's sliders.
    private var curve: some View {
        Canvas { ctx, size in
            ctx.stroke(Path { p in
                p.move(to: CGPoint(x: 0, y: size.height / 2))
                p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            }, with: .color(Skin.greenDim), lineWidth: 1)
            let g = player.eqGains
            var path = Path()
            for (i, v) in g.enumerated() {
                let x = 6 + (size.width - 12) * CGFloat(i) / CGFloat(g.count - 1)
                let y = size.height / 2 - CGFloat(v / 12) * (size.height / 2 - 4)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(Skin.green), lineWidth: 1.5)
        }
    }
}

/// Big visualizer with cover art.
struct VisView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var plugins: Plugins
    @AppStorage("bigVisMode") private var mode = 0

    var body: some View {
        ClassicWindow(title: "Soranix Visuals") {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    art
                        .frame(width: 120, height: 120)
                        .lcd()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(player.current?.title ?? "Nothing playing")
                            .font(Skin.mono(15, .bold))
                            .lineLimit(2)
                        Text(player.current?.artist ?? "")
                            .font(Skin.mono(12))
                            .lineLimit(1)
                        Text(player.current?.album ?? "")
                            .font(Skin.mono(12))
                            .opacity(0.7)
                            .lineLimit(1)
                        if let info = player.fileInfo {
                            Text("\(info.kind)  \(info.kbps) kbps  \(info.kHz) kHz")
                                .font(Skin.mono(10))
                                .foregroundStyle(Skin.label)
                        }
                    }
                    .foregroundStyle(Skin.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if mode == 2 && plugins.lyricsOn {
                    LyricsView()
                        .frame(maxHeight: .infinity)
                } else {
                    VisualizerCanvas(visuals: player.visuals, mode: mode == 2 ? 0 : mode, barGap: 3)
                        .padding(6)
                        .frame(maxHeight: .infinity)
                        .lcd()
                        .contentShape(Rectangle())
                        .onTapGesture { mode = mode == 0 ? 1 : 0 }
                }
                HStack(spacing: 4) {
                    Button("SPECTRUM") { mode = 0 }.buttonStyle(.classic(lit: mode == 0))
                    Button("SCOPE") { mode = 1 }.buttonStyle(.classic(lit: mode == 1))
                    if plugins.lyricsOn {
                        Button("LYRICS") { mode = 2 }.buttonStyle(.classic(lit: mode == 2))
                    }
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder private var art: some View {
        if let t = player.current, let img = library.artwork(for: t) {
            Image(uiImage: img).resizable().scaledToFill().clipped()
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 40))
                .foregroundStyle(Skin.greenDim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
