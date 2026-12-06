import Foundation

/// Un punto de anclaje del modo Pen (como la pluma de Illustrator).
/// Entre dos anclas la curva es un tramo Bézier cúbico en escala logarítmica de frecuencia.
/// - Suave: tiene manejadores; `slope` es su inclinación (dB por octava).
/// - Esquina: sin manejadores, los tramos llegan rectos.
struct PenAnchor: Codable, Equatable, Identifiable {
    var id = UUID()
    var freq: Double
    var gain: Double
    var slope: Double = 0
    var corner = false

    enum CodingKeys: String, CodingKey { case freq, gain, slope, corner }

    init(freq: Double, gain: Double, slope: Double = 0, corner: Bool = false) {
        self.freq = freq
        self.gain = gain
        self.slope = slope
        self.corner = corner
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        freq = try c.decode(Double.self, forKey: .freq)
        gain = try c.decodeIfPresent(Double.self, forKey: .gain) ?? 0
        slope = try c.decodeIfPresent(Double.self, forKey: .slope) ?? 0
        corner = try c.decodeIfPresent(Bool.self, forKey: .corner) ?? false
    }

    var x: Double { log2(freq) }
}

enum PenMath {
    static let maxSlope = 24.0
    static let samples = 96
    /// Largo del manejador en los extremos (no hay vecino), en octavas.
    static let edgeHandle = 0.5

    static func sorted(_ a: [PenAnchor]) -> [PenAnchor] { a.sorted { $0.freq < $1.freq } }

    /// Largo de los manejadores izquierdo y derecho de cada ancla (en octavas): 1/3 del tramo.
    static func handles(_ a: [PenAnchor], _ i: Int) -> (left: Double, right: Double) {
        guard !a[i].corner else { return (0, 0) }
        let left = i > 0 ? (a[i].x - a[i - 1].x) / 3 : edgeHandle
        let right = i < a.count - 1 ? (a[i + 1].x - a[i].x) / 3 : edgeHandle
        return (left, right)
    }

    /// Posiciones (frecuencia, dB) de los dos manejadores de un ancla, para dibujarlos.
    static func handlePoints(_ a: [PenAnchor], _ i: Int) -> (left: (Double, Double), right: (Double, Double))? {
        guard a.indices.contains(i), !a[i].corner else { return nil }
        let (hl, hr) = handles(a, i)
        let p = a[i]
        return ((pow(2, p.x - hl), p.gain - hl * p.slope), (pow(2, p.x + hr), p.gain + hr * p.slope))
    }

    /// Valor de la curva (dB) en una frecuencia.
    static func value(_ a: [PenAnchor], at freq: Double) -> Double {
        guard let first = a.first, let last = a.last else { return 0 }
        let x = log2(freq)
        if x <= first.x { return first.gain }
        if x >= last.x { return last.gain }
        var i = 0
        while i < a.count - 2 && a[i + 1].x < x { i += 1 }
        let p0 = a[i], p3 = a[i + 1]
        let h0 = handles(a, i).right, h3 = handles(a, i + 1).left
        let xs = (p0.x, p0.x + h0, p3.x - h3, p3.x)
        let ys = (p0.gain, p0.gain + h0 * p0.slope, p3.gain - h3 * p3.slope, p3.gain)
        // x(t) es creciente: se busca t por bisección.
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let t = (lo + hi) / 2
            if bezier(xs, t) < x { lo = t } else { hi = t }
        }
        return bezier(ys, (lo + hi) / 2)
    }

    private static func bezier(_ p: (Double, Double, Double, Double), _ t: Double) -> Double {
        let u = 1 - t
        return u * u * u * p.0 + 3 * u * u * t * p.1 + 3 * u * t * t * p.2 + t * t * t * p.3
    }

    /// Curva densa para el motor de audio (lista de [frecuencia, dB]).
    static func points(_ anchors: [PenAnchor], count: Int = samples) -> [[Double]] {
        let a = sorted(anchors)
        guard !a.isEmpty else { return [] }
        let lo = log10(EQMath.minHz), hi = log10(EQMath.maxHz)
        return (0..<count).map { i in
            let f = pow(10, lo + (hi - lo) * Double(i) / Double(count - 1))
            let v = min(max(value(a, at: f), -30), 30)
            return [(f * 10).rounded() / 10, (v * 100).rounded() / 100]
        }
    }

    /// Inclinación automática (Catmull-Rom): sigue a los vecinos. En los extremos, plana.
    static func autoSlope(_ a: [PenAnchor], _ i: Int) -> Double {
        guard i > 0, i < a.count - 1 else { return 0 }
        let s = (a[i + 1].gain - a[i - 1].gain) / (a[i + 1].x - a[i - 1].x)
        return min(max(s, -maxSlope), maxSlope)
    }

    static func smoothAll(_ anchors: [PenAnchor]) -> [PenAnchor] {
        var a = sorted(anchors)
        for i in a.indices {
            a[i].corner = false
            a[i].slope = autoSlope(a, i)
        }
        return a
    }

    /// Anclas que siguen una curva cualquiera (para pasar de Parametric a Pen sin cambiar el sonido).
    static func anchors(following curve: ([Double]) -> [Double], freqs: [Double] = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]) -> [PenAnchor] {
        let up = freqs.map { $0 * pow(2, 0.05) }
        let down = freqs.map { $0 / pow(2, 0.05) }
        let v = curve(freqs), vu = curve(up), vd = curve(down)
        return freqs.indices.map { i in
            let s = (vu[i] - vd[i]) / 0.1
            return PenAnchor(freq: freqs[i], gain: (v[i] * 10).rounded() / 10,
                             slope: min(max(s, -maxSlope), maxSlope))
        }
    }

    /// Anclas a partir de una curva dibujada antigua (lista de puntos): se toma una cada tanto.
    static func anchors(fromPoints pts: [[Double]], max: Int = 10) -> [PenAnchor] {
        let valid = pts.filter { $0.count == 2 && $0[0] > 0 }.sorted { $0[0] < $1[0] }
        guard !valid.isEmpty else { return [] }
        let step = Swift.max(1, valid.count / max)
        var picked = stride(from: 0, to: valid.count, by: step).map { valid[$0] }
        if let last = valid.last, picked.last.map({ $0[0] }) != last[0] { picked.append(last) }
        return smoothAll(picked.map { PenAnchor(freq: $0[0], gain: $0[1]) })
    }
}

extension Layer {
    /// Recalcula la curva densa que usa el motor a partir de las anclas.
    mutating func syncPen() {
        anchors = PenMath.sorted(anchors)
        points = PenMath.points(anchors)
    }
}
