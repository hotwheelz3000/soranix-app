import SwiftUI

/// Soranix's classic desktop-player colors, from its style.css.
enum Skin {
    static let panel1 = Color(hex: 0x3C3D55)
    static let panelMid = Color(hex: 0x30314A)
    static let panel2 = Color(hex: 0x262738)
    static let hi = Color(hex: 0x6D6F8E)
    static let lo = Color(hex: 0x0F1019)
    static let green = Color(hex: 0x00F800)
    static let greenDim = Color(hex: 0x0B2E0B)
    static let btn1 = Color(hex: 0xC4C7D6)
    static let btn2 = Color(hex: 0x8C90A8)
    static let ico = Color(hex: 0x232538)
    static let label = Color(hex: 0xC8CAD8)
    static let selection = Color(hex: 0x0000C6)
    static let ridgeLight = Color(hex: 0xD6C89A)
    static let ridgeDark = Color(hex: 0x5C5440)

    static let desktop = RadialGradient(
        colors: [Color(hex: 0x2A5A70), Color(hex: 0x163040), Color(hex: 0x0C1C26)],
        center: UnitPoint(x: 0.3, y: 0.2), startRadius: 0, endRadius: 900)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func labelFont(_ size: CGFloat) -> Font { .system(size: size, weight: .bold) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// A beveled window body with the gold-ridged title bar.
struct ClassicWindow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(title: title)
            content
        }
        .background(LinearGradient(colors: [Skin.panel1, Skin.panelMid, Skin.panel2], startPoint: .top, endPoint: .bottom))
        .overlay(Bevel())
    }
}

struct Bevel: View {
    var inset = false
    var body: some View {
        ZStack {
            Rectangle().strokeBorder(Skin.lo, lineWidth: 1)
            Rectangle()
                .strokeBorder(LinearGradient(colors: inset ? [Skin.lo, Skin.hi] : [Skin.hi, Color(hex: 0x14151F)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .padding(1)
        }
        .allowsHitTesting(false)
    }
}

struct TitleBar: View {
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Ridge()
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .tracking(2)
                .foregroundStyle(Color(hex: 0xE8E8F0))
                .lineLimit(1)
                .fixedSize()
            Ridge()
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(LinearGradient(colors: [Color(hex: 0x4A4B63), Color(hex: 0x2C2D40)], startPoint: .top, endPoint: .bottom))
    }
}

struct Ridge: View {
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 0
            var light = true
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1.5)),
                         with: .color(light ? Skin.ridgeLight : Skin.ridgeDark))
                y += 1.5
                light.toggle()
            }
        }
        .frame(height: 11)
    }
}

/// Black LCD box with a sunken edge.
struct LCD: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.black)
            .overlay(Rectangle().strokeBorder(Color.black, lineWidth: 1))
            .overlay(alignment: .bottomTrailing) {
                Rectangle().stroke(Skin.hi, lineWidth: 1).offset(x: 1, y: 1).allowsHitTesting(false)
            }
    }
}

extension View {
    func lcd() -> some View { modifier(LCD()) }
}

/// Light gray beveled button, like the transport buttons.
struct ClassicButtonStyle: ButtonStyle {
    var lit: Bool?

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            if let lit {
                Rectangle()
                    .fill(lit ? Skin.green : Skin.greenDim)
                    .frame(width: 6, height: 6)
                    .overlay(Rectangle().stroke(Color.black, lineWidth: 0.5))
            }
            configuration.label
        }
        .font(Skin.labelFont(11))
        .foregroundStyle(Skin.ico)
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(
            LinearGradient(colors: configuration.isPressed ? [Skin.btn2, Skin.btn1] : [Skin.btn1, Skin.btn2],
                           startPoint: .top, endPoint: .bottom))
        .overlay(Rectangle().strokeBorder(Color.black, lineWidth: 1))
        .overlay(
            Rectangle()
                .strokeBorder(configuration.isPressed ? Skin.btnLo : Color.white.opacity(0.6), lineWidth: 1)
                .padding(1))
        .contentShape(Rectangle())
    }
}

extension Skin {
    static let btnLo = Color(hex: 0x3B3E52)
}

extension ButtonStyle where Self == ClassicButtonStyle {
    static var classic: ClassicButtonStyle { ClassicButtonStyle() }
    static func classic(lit: Bool) -> ClassicButtonStyle { ClassicButtonStyle(lit: lit) }
}

/// Groove-and-thumb slider for seek, volume and the EQ bands.
struct ClassicSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var vertical = false
    var onBegin: (() -> Void)?
    var onEnd: ((Double) -> Void)?

    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let length = vertical ? g.size.height : g.size.width
            let thumbLen: CGFloat = vertical ? 12 : 26
            let travel = max(1, length - thumbLen)
            let span = range.upperBound - range.lowerBound
            let frac = span > 0 ? min(1, max(0, (value - range.lowerBound) / span)) : 0
            ZStack(alignment: vertical ? .bottom : .leading) {
                Group {
                    if vertical {
                        Rectangle().fill(Color.black).frame(width: 5)
                            .overlay(Rectangle().stroke(Skin.hi, lineWidth: 0.5))
                            .frame(maxWidth: .infinity)
                    } else {
                        Rectangle().fill(Color.black).frame(height: 6)
                            .overlay(Rectangle().stroke(Skin.hi, lineWidth: 0.5))
                            .frame(maxHeight: .infinity)
                    }
                }
                Rectangle()
                    .fill(LinearGradient(colors: [Skin.btn1, Skin.btn2], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().strokeBorder(Color.black, lineWidth: 1))
                    .overlay(Rectangle().fill(dragging ? Skin.green : Skin.ico).frame(width: vertical ? 8 : 2, height: vertical ? 2 : 8))
                    .frame(width: vertical ? 22 : thumbLen, height: vertical ? thumbLen : 16)
                    .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
                    .offset(x: vertical ? 0 : frac * travel, y: vertical ? -frac * travel : 0)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging {
                            dragging = true
                            onBegin?()
                        }
                        let pos = vertical ? length - v.location.y : v.location.x
                        let f = min(1, max(0, (pos - thumbLen / 2) / travel))
                        value = range.lowerBound + f * span
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd?(value)
                    })
        }
    }
}

/// Spectrum bars (green to red, gray peaks) or an oscilloscope line.
struct VisualizerCanvas: View {
    @ObservedObject var visuals: Visuals
    var mode: Int
    var barGap: CGFloat = 1

    var body: some View {
        Canvas { ctx, size in
            switch mode {
            case 0:
                let n = visuals.bars.count
                let w = (size.width - barGap * CGFloat(n - 1)) / CGFloat(n)
                let grad = Gradient(colors: [Color(hex: 0x18C818), Color(hex: 0x9CE010), Color(hex: 0xE8D010), Color(hex: 0xE84010)])
                for i in 0..<n {
                    let x = CGFloat(i) * (w + barGap)
                    let h = CGFloat(visuals.bars[i]) * size.height
                    if h > 0.5 {
                        ctx.fill(Path(CGRect(x: x, y: size.height - h, width: w, height: h)),
                                 with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: size.height), endPoint: .zero))
                    }
                    let py = size.height - CGFloat(visuals.peaks[i]) * size.height
                    ctx.fill(Path(CGRect(x: x, y: min(size.height - 1, py), width: w, height: 1)),
                             with: .color(Color(hex: 0x969696)))
                }
            case 1:
                var path = Path()
                let pts = visuals.wave
                for (i, s) in pts.enumerated() {
                    let x = size.width * CGFloat(i) / CGFloat(max(1, pts.count - 1))
                    let y = size.height / 2 - CGFloat(max(-1, min(1, s * 1.6))) * size.height / 2
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(path, with: .color(Color(hex: 0xE8D010)), lineWidth: 1)
            default:
                break
            }
        }
        .drawingGroup()
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds.rounded(.down))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}
