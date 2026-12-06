import AppKit
import SwiftUI

/// Gráfica del ecualizador, como la de Luna Player:
/// - Arrastrar un punto: izquierda/derecha cambia la frecuencia, arriba/abajo la ganancia.
/// - Rueda o dos dedos sobre la gráfica: cambia la Q del punto elegido.
/// - Doble clic en un hueco: agrega un punto. Suprimir: lo borra.
/// - Modo Pen: dibujas la curva con el mouse.
/// - Pellizcar: zoom.
struct EqGraphView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(EditorState.self) private var editor
    @Environment(AudioController.self) private var audio
    @Environment(\.accent) private var accent

    @Local private var dragging: Int?
    @Local private var penStroke: [[Double]] = []
    @Local private var hovering = false
    @Local private var scrollMonitor: Any?
    @Local private var zoomStart: (Double, Double)?

    private var profile: Profile { store.editing }
    private var layers: [Layer] { profile.layers(for: editor.group) }
    private var layer: Layer? {
        let l = layers
        return l.isEmpty ? nil : l[profile.clampedLayerIndex(editor.layerIndex, group: editor.group)]
    }
    private var mode: EditorMode { layer?.kind == .pen ? .pen : .parametric }

    // MARK: - Escalas

    private func x(_ f: Double, _ w: CGFloat) -> CGFloat {
        CGFloat((log10(f) - log10(editor.zoomLo)) / (log10(editor.zoomHi) - log10(editor.zoomLo))) * w
    }

    private func freq(_ x: CGFloat, _ w: CGFloat) -> Double {
        let t = Double(x / max(w, 1))
        return pow(10, log10(editor.zoomLo) + t * (log10(editor.zoomHi) - log10(editor.zoomLo)))
    }

    private func y(_ db: Double, _ h: CGFloat) -> CGFloat {
        let c = min(max(db, EQMath.minDb), EQMath.maxDb)
        return CGFloat(1 - (c - EQMath.minDb) / (EQMath.maxDb - EQMath.minDb)) * h
    }

    private func db(_ y: CGFloat, _ h: CGFloat) -> Double {
        let g = EQMath.minDb + (1 - Double(y / max(h, 1))) * (EQMath.maxDb - EQMath.minDb)
        return min(max((g * 2).rounded() / 2, EQMath.minDb), EQMath.maxDb)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let freqs = EQMath.logFreqs(EditorState.graphPoints, from: editor.zoomLo, to: editor.zoomHi)
            let total = EQMath.profileCurve(profile, freqs: freqs)
            let layerCurve: [Double]? = (layers.count > 1 || editor.group != .all) ? layer.map { EQMath.layerCurve($0, freqs: freqs) } : nil
            let selected = selectedBand
            let bandCurve = selected.map { EQMath.bandCurve($0, freqs: freqs) }
            let power = store.settings.enabled ? 1.0 : 0.25

            Canvas { ctx, size in
                drawGrid(ctx, size)
                // Curva total con relleno degradado hacia 0 dB.
                var line = Path()
                for (i, v) in total.enumerated() {
                    let p = CGPoint(x: CGFloat(i) / CGFloat(total.count - 1) * size.width, y: y(v * power, size.height))
                    if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                var fill = line
                fill.addLine(to: CGPoint(x: size.width, y: y(0, size.height)))
                fill.addLine(to: CGPoint(x: 0, y: y(0, size.height)))
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(0.45), accent.opacity(0.03)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))

                // Capa actual (si hay varias) y campana del punto elegido.
                if let lc = layerCurve {
                    ctx.stroke(curvePath(lc, size), with: .color(Theme.ink.opacity(0.35)),
                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                if let bc = bandCurve {
                    ctx.stroke(curvePath(bc, size), with: .color(Theme.ink.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                // Lo que suena de verdad cuando hay un ajuste (Pen, Multiply, Over).
                if let r = editor.realized, r.count == total.count {
                    ctx.stroke(curvePath(r.map { $0 * power }, size), with: .color(Theme.knob.opacity(0.8)),
                               style: StrokeStyle(lineWidth: 1.2, dash: [2, 3]))
                }
                ctx.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))

                if mode == .pen {
                    drawPen(ctx, size)
                } else {
                    drawNodes(ctx, size)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(w: w, h: h))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in addBand(at: v.location, w: w, h: h) })
            .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { v in select(at: v.location, w: w, h: h) })
            .simultaneousGesture(MagnifyGesture().onChanged { v in zoom(by: v.magnification, around: v.startLocation.x, w: w) }
                .onEnded { _ in zoomStart = nil })
            .onHover { hovering = $0 }
            .onAppear { installScrollMonitor() }
            .onDisappear { removeScrollMonitor() }
            .focusable()
            .focusEffectDisabled()
            .onDeleteCommand { removeSelected() }
            .onChange(of: profile) { _, p in editor.scheduleRealized(for: p) }
            .onChange(of: editor.zoomLo) { _, _ in editor.scheduleRealized(for: profile) }
        }
    }

    // MARK: - Dibujo

    private func curvePath(_ c: [Double], _ size: CGSize) -> Path {
        var p = Path()
        for (i, v) in c.enumerated() {
            let pt = CGPoint(x: CGFloat(i) / CGFloat(max(c.count - 1, 1)) * size.width, y: y(v, size.height))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }

    private func drawGrid(_ ctx: GraphicsContext, _ size: CGSize) {
        for d in stride(from: -20.0, through: 20.0, by: 10.0) {
            let yy = y(d, size.height)
            var p = Path()
            p.move(to: CGPoint(x: 0, y: yy))
            p.addLine(to: CGPoint(x: size.width, y: yy))
            ctx.stroke(p, with: .color(Theme.ink.opacity(d == 0 ? 0.28 : 0.08)), lineWidth: d == 0 ? 1.5 : 1)
            let label = d > 0 ? "+\(Int(d))" : "\(Int(d))"
            ctx.draw(Text(label).font(Theme.font(11)).foregroundStyle(Theme.faint),
                     at: CGPoint(x: 8, y: min(yy + 4, size.height - 14)), anchor: .topLeading)
        }
        let marks: [(Double, String)] = [(30, "30"), (50, "50"), (100, "100 Hz"), (200, "200"), (500, "500"),
                                         (1000, "1 kHz"), (2000, "2k"), (5000, "5k"), (10000, "10 kHz"), (15000, "15k")]
        for (f, label) in marks where f > editor.zoomLo && f < editor.zoomHi {
            let xx = x(f, size.width)
            var p = Path()
            p.move(to: CGPoint(x: xx, y: 0))
            p.addLine(to: CGPoint(x: xx, y: size.height))
            let major = f == 100 || f == 1000 || f == 10000
            ctx.stroke(p, with: .color(Theme.ink.opacity(major ? 0.12 : 0.05)), lineWidth: 1)
            ctx.draw(Text(label).font(Theme.font(11)).foregroundStyle(Theme.faint),
                     at: CGPoint(x: xx + 5, y: size.height - 6), anchor: .bottomLeading)
        }
    }

    private func drawNodes(_ ctx: GraphicsContext, _ size: CGSize) {
        guard let layer else { return }
        for (i, b) in layer.bands.enumerated() {
            let p = CGPoint(x: x(b.freq, size.width), y: y(b.type.usesGain ? b.gain : 0, size.height))
            let sel = i == editor.selectedBand
            let effective = b.type.usesGain ? b.gain + profile.preampDb : 0
            let tone = Theme.overloadTint(accent, effective)
            let alpha = b.enabled ? 1.0 : 0.35
            if sel {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)), with: .color(tone.opacity(0.28)))
            }
            let r: CGFloat = sel ? 9 : 6
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                     with: .color((sel ? Theme.overloadTint(Theme.ink, effective) : tone).opacity(alpha)))
            let ir: CGFloat = sel ? 3.5 : 2.5
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - ir, y: p.y - ir, width: 2 * ir, height: 2 * ir)), with: .color(Theme.dark))
            let ly = p.y < 32 ? p.y + 26 : p.y - 22
            ctx.draw(Text("\(i + 1)").font(Theme.font(12, .medium)).foregroundStyle(Theme.ink.opacity(0.9 * alpha)),
                     at: CGPoint(x: p.x, y: ly))
        }
    }

    private func drawPen(_ ctx: GraphicsContext, _ size: CGSize) {
        guard let layer else { return }
        let pts = penStroke.isEmpty ? layer.points : mergedPoints(layer.points, penStroke)
        for pt in pts where pt.count == 2 && pt[0] >= editor.zoomLo && pt[0] <= editor.zoomHi {
            let p = CGPoint(x: x(pt[0], size.width), y: y(pt[1], size.height))
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(Theme.ink.opacity(0.8)))
        }
    }

    // MARK: - Puntos

    private var selectedBand: Band? {
        guard mode == .parametric, let layer, layer.bands.indices.contains(editor.selectedBand) else { return nil }
        return layer.bands[editor.selectedBand]
    }

    private func nearest(_ loc: CGPoint, w: CGFloat, h: CGFloat, maxDist: CGFloat = 28) -> Int? {
        guard let layer else { return nil }
        var best: Int?
        var bestD = maxDist
        for (i, b) in layer.bands.enumerated() {
            let dx = x(b.freq, w) - loc.x
            let dy = y(b.type.usesGain ? b.gain : 0, h) - loc.y
            let d = (dx * dx + dy * dy).squareRoot()
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    private func updateLayer(_ change: (inout Layer) -> Void) {
        store.edit { p in
            var ls = p.layers(for: editor.group)
            guard !ls.isEmpty else { return }
            let i = p.clampedLayerIndex(editor.layerIndex, group: editor.group)
            change(&ls[i])
            p.setLayers(ls, for: editor.group)
        }
    }

    private func dragGesture(w: CGFloat, h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                if mode == .pen {
                    let f = freq(min(max(g.location.x, 0), w), w)
                    let d = min(max(EQMath.minDb + (1 - Double(g.location.y / h)) * (EQMath.maxDb - EQMath.minDb), -20), 20)
                    penStroke.append([f, (d * 10).rounded() / 10])
                    return
                }
                if dragging == nil {
                    dragging = nearest(g.startLocation, w: w, h: h)
                    if let i = dragging { editor.selectedBand = i }
                }
                guard let i = dragging else { return }
                let f = min(max(freq(min(max(g.location.x, 0), w), w), 20), 20000)
                let gain = db(min(max(g.location.y, 0), h), h)
                updateLayer { l in
                    guard l.bands.indices.contains(i) else { return }
                    l.bands[i].freq = f < 1000 ? f.rounded() : (f / 10).rounded() * 10
                    if l.bands[i].type.usesGain { l.bands[i].gain = gain }
                }
            }
            .onEnded { _ in
                if mode == .pen, !penStroke.isEmpty {
                    let stroke = penStroke
                    updateLayer { l in l.points = mergedPoints(l.points, stroke) }
                    penStroke = []
                }
                dragging = nil
            }
    }

    /// Reemplaza los puntos del dibujo que quedan dentro del tramo nuevo.
    private func mergedPoints(_ old: [[Double]], _ stroke: [[Double]]) -> [[Double]] {
        guard let lo = stroke.map({ $0[0] }).min(), let hi = stroke.map({ $0[0] }).max() else { return old }
        // Un punto cada ~1/24 de octava basta: se reduce el trazo.
        var thinned: [[Double]] = []
        for p in stroke.sorted(by: { $0[0] < $1[0] }) {
            if let last = thinned.last, log2(p[0] / last[0]) < 1.0 / 24 { continue }
            thinned.append(p)
        }
        let kept = old.filter { $0.count == 2 && ($0[0] < lo || $0[0] > hi) }
        return (kept + thinned).sorted { $0[0] < $1[0] }
    }

    private func select(at loc: CGPoint, w: CGFloat, h: CGFloat) {
        if mode == .parametric, let i = nearest(loc, w: w, h: h) { editor.selectedBand = i }
    }

    private func addBand(at loc: CGPoint, w: CGFloat, h: CGFloat) {
        guard mode == .parametric, let layer, nearest(loc, w: w, h: h) == nil,
              layer.bands.count < EditorState.maxBands else { return }
        let f = freq(loc.x, w)
        let band = Band(freq: f < 1000 ? f.rounded() : (f / 10).rounded() * 10, gain: db(loc.y, h))
        updateLayer { $0.bands.append(band) }
        editor.selectedBand = layer.bands.count
    }

    private func removeSelected() {
        guard mode == .parametric, let layer, layer.bands.indices.contains(editor.selectedBand) else { return }
        let i = editor.selectedBand
        updateLayer { $0.bands.remove(at: i) }
        editor.selectedBand = max(0, i - 1)
    }

    // MARK: - Q con la rueda y zoom

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard hovering, mode == .parametric, let b = selectedBand else { return event }
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.05
            let q = min(max(b.q * pow(10, delta), 0.3), 8)
            let i = editor.selectedBand
            updateLayer { l in if l.bands.indices.contains(i) { l.bands[i].q = (q * 100).rounded() / 100 } }
            return nil
        }
    }

    private func removeScrollMonitor() {
        if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        scrollMonitor = nil
    }

    private func zoom(by m: CGFloat, around px: CGFloat, w: CGFloat) {
        if zoomStart == nil { zoomStart = (editor.zoomLo, editor.zoomHi) }
        guard let start = zoomStart else { return }
        let lo0 = start.0, hi0 = start.1
        let a = log10(lo0), b = log10(hi0)
        let center = a + Double(px / max(w, 1)) * (b - a)
        let span = min(max((b - a) / Double(max(m, 0.1)), 0.5), 3)
        var lo = center - span * Double(px / max(w, 1))
        var hi = lo + span
        if lo < log10(EQMath.minHz) { lo = log10(EQMath.minHz); hi = lo + span }
        if hi > log10(EQMath.maxHz) { hi = log10(EQMath.maxHz); lo = hi - span }
        editor.zoomLo = pow(10, lo)
        editor.zoomHi = pow(10, hi)
    }
}
