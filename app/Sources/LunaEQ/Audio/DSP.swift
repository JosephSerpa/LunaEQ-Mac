import CLunaDSP
import Foundation

/// Un motor de audio en Rust (una instancia por app con perfil propio + una para el resto).
final class DSPEngine {
    let raw: OpaquePointer

    init(sampleRate: Double) {
        raw = luna_engine_new(sampleRate)
    }

    deinit { luna_engine_free(raw) }

    @discardableResult
    func setProfile(_ p: Profile) -> Bool {
        let data = p.jsonData()
        return data.withUnsafeBytes { buf in
            luna_engine_set_profile_json(raw, buf.bindMemory(to: UInt8.self).baseAddress, buf.count) == 0
        }
    }

    func setSampleRate(_ sr: Double) { luna_engine_set_sample_rate(raw, sr) }
    func setChannels(_ n: Int) { luna_engine_set_channels(raw, UInt32(n), nil) }
    func setBypass(_ on: Bool) { luna_engine_set_bypass(raw, on) }
    /// Tono inaudible de 25 Hz para que audífonos Bluetooth no se duerman. nil = apagado.
    func setKeepAlive(db: Double?) { luna_engine_set_keepalive_db(raw, Float(db ?? -200)) }
    func takePeakDb() -> Float { luna_engine_take_peak_db(raw) }
    func collect() { luna_engine_collect(raw) }
}

/// Curvas para la gráfica (misma matemática que el audio).
enum EQMath {
    static let minHz = 20.0
    static let maxHz = 20_000.0
    static let minDb = -20.0
    static let maxDb = 20.0
    static let sampleRate = 48_000.0

    static func logFreqs(_ n: Int, from lo: Double = minHz, to hi: Double = maxHz) -> [Double] {
        let a = log10(lo), b = log10(hi)
        return (0..<n).map { pow(10, a + (b - a) * Double($0) / Double(max(n - 1, 1))) }
    }

    /// Curva total de un perfil (capas principales + preamp). `realized` = lo que suena de verdad.
    static func profileCurve(_ p: Profile, freqs: [Double], realized: Bool = false) -> [Double] {
        var out = [Double](repeating: 0, count: freqs.count)
        let data = p.jsonData()
        data.withUnsafeBytes { buf in
            freqs.withUnsafeBufferPointer { f in
                out.withUnsafeMutableBufferPointer { o in
                    _ = luna_profile_curve(buf.bindMemory(to: UInt8.self).baseAddress, buf.count, sampleRate, realized,
                                           f.baseAddress, o.baseAddress, freqs.count)
                }
            }
        }
        return out
    }

    static func layerCurve(_ layer: Layer, freqs: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: freqs.count)
        let data = (try? JSONEncoder().encode(layer)) ?? Data()
        data.withUnsafeBytes { buf in
            freqs.withUnsafeBufferPointer { f in
                out.withUnsafeMutableBufferPointer { o in
                    _ = luna_layer_curve(buf.bindMemory(to: UInt8.self).baseAddress, buf.count, sampleRate,
                                         f.baseAddress, o.baseAddress, freqs.count)
                }
            }
        }
        return out
    }

    static func bandCurve(_ b: Band, freqs: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: freqs.count)
        freqs.withUnsafeBufferPointer { f in
            out.withUnsafeMutableBufferPointer { o in
                luna_band_curve(b.type.index, b.freq, b.gain, b.q, sampleRate, f.baseAddress, o.baseAddress, freqs.count)
            }
        }
        return out
    }

    /// Convierte una capa dibujada en puntos que suenan igual.
    static func fitLayer(_ layer: Layer, maxFilters: Int = 12) -> [Band] {
        let data = (try? JSONEncoder().encode(layer)) ?? Data()
        let ptr: UnsafeMutablePointer<CChar>? = data.withUnsafeBytes { buf in
            luna_fit_layer(buf.bindMemory(to: UInt8.self).baseAddress, buf.count, UInt32(maxFilters))
        }
        guard let ptr else { return [] }
        defer { luna_string_free(ptr) }
        return (try? JSONDecoder().decode([Band].self, from: Data(String(cString: ptr).utf8))) ?? []
    }

    struct AutoEqResult: Decodable {
        var preampDb: Double?
        var layer: Layer?
        var error: String?
    }

    static func parseAutoEq(_ text: String, name: String) -> AutoEqResult {
        let t = Array(text.utf8), n = Array(name.utf8)
        guard let ptr = luna_autoeq_parse(t, t.count, n, n.count) else {
            return AutoEqResult(error: "?")
        }
        defer { luna_string_free(ptr) }
        let json = String(cString: ptr)
        return (try? JSONDecoder().decode(AutoEqResult.self, from: Data(json.utf8))) ?? AutoEqResult(error: json)
    }
}
