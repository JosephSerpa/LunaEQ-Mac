import AppKit
import CoreText
import SwiftUI

/// Estilo de Luna Player: fondo café cálido, tarjetas translúcidas y un acento dorado.
enum Theme {
    static let bgTop = Color(hex: 0x2A201B)
    static let bgBottom = Color(hex: 0x6B5A4F)
    static let ink = Color(hex: 0xF4EEE7)
    static let soft = ink.opacity(0.72)
    static let faint = ink.opacity(0.45)
    static let card = Color.white.opacity(0.08)
    static let cardStroke = Color.white.opacity(0.12)
    static let preamp = Color(hex: 0xE3956F)
    static let knob = Color(hex: 0xFFC8C2)
    static let overload = Color(hex: 0xFF4545)
    static let dark = Color(hex: 0x0A0A0F)

    static let background = LinearGradient(colors: [bgTop, Color(hex: 0x4A3C34), bgBottom],
                                           startPoint: .top, endPoint: .bottom)

    /// Outfit (la fuente de Luna Player). Cada peso es un archivo con su propio nombre.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "OutfitThin-Bold"
        case .semibold: name = "OutfitThin-SemiBold"
        case .medium: name = "OutfitThin-Medium"
        default: name = "OutfitThin-Regular"
        }
        return .custom(name, size: size)
    }

    /// Sora Light para los títulos grandes, como «Equalizer» en Luna.
    static func title(_ size: CGFloat) -> Font {
        .custom("Sora-Light", size: size)
    }

    /// Registra las fuentes de Luna (Outfit y Sora) que van dentro de la app.
    static func registerFonts() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Tiñe de rojo cuando la subida efectiva puede saturar (igual que Luna Player:
    /// empieza en +4 dB y es rojo pleno desde +12 dB).
    static func overloadTint(_ base: Color, _ effectiveDb: Double) -> Color {
        let t = min(max((effectiveDb - 4) / 8, 0), 1)
        if t <= 0 { return base }
        return base.mix(with: overload, by: t)
    }
}

/// Acento elegido por el usuario (dorado por defecto).
struct AccentKey: EnvironmentKey {
    static let defaultValue = Color(hex: 0xC8AF7C)
}

extension EnvironmentValues {
    var accent: Color {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    init(hexString: String) {
        let clean = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        self.init(hex: UInt32(clean, radix: 16) ?? 0xC8AF7C)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

// MARK: - Piezas comunes

/// Tarjeta translúcida muy redondeada.
struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

/// Botón redondo (−, +, encendido, subir/bajar capa).
struct RoundButton: View {
    let symbol: String
    var filled = false
    var size: CGFloat = 44
    var help: String = ""
    let action: () -> Void
    @Environment(\.accent) private var accent
    @Local private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(filled ? Theme.dark : Theme.ink)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? accent : Color.white.opacity(hover ? 0.1 : 0.04)))
                .overlay(Circle().stroke(filled ? Color.clear : Theme.cardStroke, lineWidth: 1))
                .shadow(color: filled ? accent.opacity(0.45) : .clear, radius: 14)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Selector segmentado en píldora: el activo va relleno de dorado.
struct PillPicker<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var height: CGFloat = 40
    @Environment(\.accent) private var accent
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { opt in
                let on = opt == selection
                Text(label(opt))
                    .font(Theme.font(14, on ? .semibold : .regular))
                    .foregroundStyle(on ? Theme.dark : Theme.soft)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .frame(height: height - 8)
                    .background {
                        if on {
                            Capsule().fill(accent).matchedGeometryEffect(id: "pill", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selection = opt }
                    }
            }
        }
        .padding(4)
        .frame(height: height)
        .background(Capsule().fill(Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
    }
}

/// Ícono «!» de ayuda, como en Luna. Al hacer clic muestra la explicación.
struct InfoDot: View {
    let text: String
    @Local private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "exclamationmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.soft)
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(Theme.soft, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(Theme.font(13))
                .padding(14)
                .frame(width: 260, alignment: .leading)
        }
    }
}

/// Slider estilo Luna: barra dorada hasta el valor, marcador blanco, resto gris.
/// Con `centered`, la barra sale desde el centro (para ganancias en dB).
struct LunaSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var logarithmic = false
    var centered = false
    var step: Double = 0
    var disabled = false
    @Environment(\.accent) private var accent

    private func norm(_ v: Double) -> Double {
        if logarithmic {
            return (log10(v) - log10(range.lowerBound)) / (log10(range.upperBound) - log10(range.lowerBound))
        }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denorm(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        var v: Double
        if logarithmic {
            v = pow(10, log10(range.lowerBound) + t * (log10(range.upperBound) - log10(range.lowerBound)))
        } else {
            v = range.lowerBound + t * (range.upperBound - range.lowerBound)
        }
        if step > 0 { v = (v / step).rounded() * step }
        return min(max(v, range.lowerBound), range.upperBound)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let t = norm(value)
            let x = CGFloat(t) * w
            let origin = centered ? CGFloat(norm(0)) * w : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 10)
                Capsule().fill(disabled ? Theme.faint : accent)
                    .frame(width: max(abs(x - origin), 4), height: 10)
                    .offset(x: min(x, origin))
                RoundedRectangle(cornerRadius: 2).fill(Theme.ink)
                    .frame(width: 4, height: 30)
                    .offset(x: x - 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard !disabled else { return }
                value = denorm(Double(g.location.x / max(w, 1)))
            })
            .onTapGesture(count: 2) { if centered && !disabled { value = 0 } }
        }
        .frame(height: 32)
        .opacity(disabled ? 0.5 : 1)
    }
}

func formatHz(_ f: Double) -> String {
    f >= 1000 ? String(format: f >= 10_000 ? "%.0f kHz" : "%.1f kHz", f / 1000).replacingOccurrences(of: ".0 kHz", with: " kHz")
        : String(format: "%.0f Hz", f)
}

func formatDb(_ g: Double) -> String {
    String(format: "%@%.1f dB", g > 0 ? "+" : "", g)
}
