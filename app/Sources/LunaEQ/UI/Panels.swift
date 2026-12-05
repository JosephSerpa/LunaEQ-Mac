import SwiftUI

/// Vista general de 20 Hz a 20 kHz con la ventana de zoom (se arrastra).
struct OverviewView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent
    @State private var grab: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let freqs = EQMath.logFreqs(140)
            let curve = EQMath.profileCurve(store.editing, freqs: freqs)
            let span = log10(EQMath.maxHz) - log10(EQMath.minHz)
            let x0 = CGFloat((log10(editor.zoomLo) - log10(EQMath.minHz)) / span) * w
            let x1 = CGFloat((log10(editor.zoomHi) - log10(EQMath.minHz)) / span) * w
            let layer = store.editing.layers(for: editor.group)
            let bands = layer.isEmpty ? [] : layer[store.editing.clampedLayerIndex(editor.layerIndex, group: editor.group)].bands

            Canvas { ctx, size in
                let zeroY = size.height / 2
                var zero = Path()
                zero.move(to: CGPoint(x: 0, y: zeroY))
                zero.addLine(to: CGPoint(x: size.width, y: zeroY))
                ctx.stroke(zero, with: .color(Theme.ink.opacity(0.25)), lineWidth: 1)
                var line = Path()
                for (i, v) in curve.enumerated() {
                    let p = CGPoint(x: CGFloat(i) / CGFloat(curve.count - 1) * size.width,
                                    y: zeroY - CGFloat(min(max(v, -20), 20) / 20) * (size.height / 2 - 6))
                    if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                var fill = line
                fill.addLine(to: CGPoint(x: size.width, y: zeroY))
                fill.addLine(to: CGPoint(x: 0, y: zeroY))
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(0.4), accent.opacity(0.04)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                ctx.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                for b in bands {
                    let px = CGFloat((log10(b.freq) - log10(EQMath.minHz)) / span) * size.width
                    let py = zeroY - CGFloat((b.type.usesGain ? b.gain : 0) / 20) * (size.height / 2 - 6)
                    ctx.fill(Path(ellipseIn: CGRect(x: px - 3, y: py - 3, width: 6, height: 6)), with: .color(accent))
                }
                let win = CGRect(x: x0, y: 1, width: max(x1 - x0, 8), height: size.height - 2)
                ctx.fill(Path(roundedRect: win, cornerRadius: 14), with: .color(accent.opacity(0.14)))
                ctx.stroke(Path(roundedRect: win.insetBy(dx: 1, dy: 1), cornerRadius: 14), with: .color(accent.opacity(0.75)), lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let t = Double(g.location.x / max(w, 1)) * span + log10(EQMath.minHz)
                let lo = log10(editor.zoomLo), hi = log10(editor.zoomHi)
                if grab == nil {
                    grab = (t >= lo && t <= hi) ? t - lo : (hi - lo) / 2
                }
                let width = hi - lo
                var newLo = t - (grab ?? 0)
                newLo = min(max(newLo, log10(EQMath.minHz)), log10(EQMath.maxHz) - width)
                editor.zoomLo = pow(10, newLo)
                editor.zoomHi = pow(10, newLo + width)
            }.onEnded { _ in grab = nil })
            .onTapGesture(count: 2) {
                withAnimation(.easeOut(duration: 0.25)) {
                    editor.zoomLo = EQMath.minHz
                    editor.zoomHi = EQMath.maxHz
                }
            }
            .frame(width: w, height: h)
        }
        .help(L("Arrastra la ventana para moverte; doble clic para ver todo.", "Drag the window to move; double-click to see everything."))
    }
}

/// Barra vertical de preamp (−20 a +20 dB). Se pone roja si el sonido satura.
struct PreampBar: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let pre = store.editing.preampDb
            let y = CGFloat(1 - (pre + 20) / 40) * h
            let zero = h / 2
            let clipping = audio.peakDb > -0.3
            let color = clipping ? Theme.overload : Theme.preamp
            ZStack(alignment: .top) {
                Capsule().fill(Color.white.opacity(0.1)).frame(width: 14)
                Capsule().fill(color.opacity(0.9))
                    .frame(width: 14, height: max(abs(zero - y), 6))
                    .offset(y: min(y, zero))
                Rectangle().fill(Theme.ink.opacity(0.5)).frame(width: 20, height: 1.5).offset(y: zero)
                Circle().fill(clipping ? Theme.overload : Theme.knob)
                    .frame(width: 26, height: 26)
                    .overlay(Circle().fill(Theme.dark).frame(width: 7, height: 7))
                    .background(Circle().fill(color.opacity(0.3)).frame(width: 40, height: 40))
                    .offset(y: y - 13)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let v = 20 - Double(min(max(g.location.y, 0), h) / h) * 40
                store.edit { $0.preampDb = (v * 2).rounded() / 2 }
            })
            .onTapGesture(count: 2) { store.edit { $0.preampDb = 0 } }
        }
        .frame(width: 44)
        .help(L("Ganancia previa: bájala si el sonido satura (se pone rojo).",
                "Preamp: lower it if the sound clips (it turns red)."))
    }
}

/// Dibujo pequeño de la forma de cada tipo de filtro (para el selector de tipo).
struct FilterShape: Shape {
    let type: FilterType
    func path(in r: CGRect) -> Path {
        var p = Path()
        let mid = r.midY, top = r.minY + 2, bot = r.maxY - 2
        switch type {
        case .peak:
            p.move(to: CGPoint(x: r.minX, y: mid))
            p.addLine(to: CGPoint(x: r.width * 0.35, y: mid))
            p.addQuadCurve(to: CGPoint(x: r.width * 0.65, y: mid), control: CGPoint(x: r.midX, y: top - 8))
            p.addLine(to: CGPoint(x: r.maxX, y: mid))
        case .lowShelf:
            p.move(to: CGPoint(x: r.minX, y: top))
            p.addCurve(to: CGPoint(x: r.width * 0.7, y: mid), control1: CGPoint(x: r.width * 0.45, y: top), control2: CGPoint(x: r.width * 0.45, y: mid))
            p.addLine(to: CGPoint(x: r.maxX, y: mid))
        case .highShelf:
            p.move(to: CGPoint(x: r.minX, y: mid))
            p.addLine(to: CGPoint(x: r.width * 0.3, y: mid))
            p.addCurve(to: CGPoint(x: r.maxX, y: top), control1: CGPoint(x: r.width * 0.55, y: mid), control2: CGPoint(x: r.width * 0.55, y: top))
        case .lowPass:
            p.move(to: CGPoint(x: r.minX, y: mid))
            p.addLine(to: CGPoint(x: r.width * 0.5, y: mid))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: bot), control: CGPoint(x: r.width * 0.8, y: mid))
        case .highPass:
            p.move(to: CGPoint(x: r.minX, y: bot))
            p.addQuadCurve(to: CGPoint(x: r.width * 0.5, y: mid), control: CGPoint(x: r.width * 0.2, y: mid))
            p.addLine(to: CGPoint(x: r.maxX, y: mid))
        case .bandPass:
            p.move(to: CGPoint(x: r.minX, y: bot))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: bot), control: CGPoint(x: r.midX, y: top - 12))
        case .notch:
            p.move(to: CGPoint(x: r.minX, y: mid))
            p.addLine(to: CGPoint(x: r.width * 0.4, y: mid))
            p.addLine(to: CGPoint(x: r.midX, y: bot))
            p.addLine(to: CGPoint(x: r.width * 0.6, y: mid))
            p.addLine(to: CGPoint(x: r.maxX, y: mid))
        }
        return p
    }
}
