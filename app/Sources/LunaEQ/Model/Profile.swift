import Foundation

// Mismo JSON que lee el motor en Rust (engine/src/model.rs).

enum FilterType: String, Codable, CaseIterable, Identifiable {
    case peak, lowShelf, highShelf, lowPass, highPass, bandPass, notch

    var id: String { rawValue }
    var index: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }

    var usesGain: Bool { self == .peak || self == .lowShelf || self == .highShelf }

    /// Q natural de cada tipo (igual que en Luna Player).
    var defaultQ: Double {
        switch self {
        case .peak, .bandPass: return 1.0
        case .notch: return 4.0
        default: return 0.71
        }
    }

    var label: String {
        switch self {
        case .peak: return L("Campana (peak)", "Bell (peak)")
        case .lowShelf: return L("Graves (low shelf)", "Low shelf")
        case .highShelf: return L("Agudos (high shelf)", "High shelf")
        case .lowPass: return L("Paso bajo", "Low pass")
        case .highPass: return L("Paso alto", "High pass")
        case .bandPass: return L("Paso banda", "Band pass")
        case .notch: return L("Muesca (notch)", "Notch")
        }
    }
}

struct Band: Codable, Equatable, Identifiable {
    var id = UUID()
    var type: FilterType
    var freq: Double
    var gain: Double = 0
    var q: Double = 1
    var enabled = true

    enum CodingKeys: String, CodingKey { case type, freq, gain, q, enabled }

    init(type: FilterType = .peak, freq: Double, gain: Double = 0, q: Double? = nil, enabled: Bool = true) {
        self.type = type
        self.freq = freq
        self.gain = gain
        self.q = q ?? type.defaultQ
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(FilterType.self, forKey: .type)
        freq = try c.decode(Double.self, forKey: .freq)
        gain = try c.decodeIfPresent(Double.self, forKey: .gain) ?? 0
        q = try c.decodeIfPresent(Double.self, forKey: .q) ?? 1
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// ¿Cambia el sonido? Una campana a 0 dB no hace nada.
    var isActive: Bool { enabled && (!type.usesGain || abs(gain) >= 0.05) }
}

enum Blend: String, Codable, CaseIterable, Identifiable {
    case add, subtract, multiply, over
    var id: String { rawValue }
    var label: String {
        switch self {
        case .add: return L("Sumar", "Add")
        case .subtract: return L("Restar", "Subtract")
        case .multiply: return L("Multiplicar", "Multiply")
        case .over: return L("Encima", "Over")
        }
    }
}

enum LayerKind: String, Codable { case parametric, pen }

struct Layer: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var enabled = true
    var blend: Blend = .add
    var opacity: Double = 1
    var kind: LayerKind = .parametric
    var bands: [Band] = []
    /// Modo Pen: anclas que edita el usuario (frecuencia, ganancia, inclinación, suave/esquina).
    var anchors: [PenAnchor] = []
    /// Modo Pen: curva densa [frecuencia Hz, ganancia dB] calculada desde las anclas. Es lo que lee el motor.
    var points: [[Double]] = []

    enum CodingKeys: String, CodingKey { case name, enabled, blend, opacity, kind, bands, anchors, points }

    init(name: String, kind: LayerKind = .parametric, bands: [Band] = [], anchors: [PenAnchor] = []) {
        self.name = name
        self.kind = kind
        self.bands = bands
        self.anchors = anchors
        if kind == .pen { syncPen() }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        blend = try c.decodeIfPresent(Blend.self, forKey: .blend) ?? .add
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        kind = try c.decodeIfPresent(LayerKind.self, forKey: .kind) ?? .parametric
        bands = try c.decodeIfPresent([Band].self, forKey: .bands) ?? []
        anchors = try c.decodeIfPresent([PenAnchor].self, forKey: .anchors) ?? []
        points = try c.decodeIfPresent([[Double]].self, forKey: .points) ?? []
        // Capas Pen de la versión anterior (trazo a mano): se convierten en anclas.
        if kind == .pen && anchors.isEmpty && !points.isEmpty {
            anchors = PenMath.anchors(fromPoints: points)
            syncPen()
        }
    }
}

/// Grupo de canales que se edita (5.1 / 7.1).
enum ChannelGroup: String, CaseIterable, Identifiable {
    case all, center, surround
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return L("Todos", "All")
        case .center: return L("Centro", "Center")
        case .surround: return L("Traseros", "Surround")
        }
    }
}

struct Profile: Codable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    var preampDb: Double = 0
    var boostDb: Double = 0
    var limiter = true
    var limiterCeilingDb: Double = -1
    var layers: [Layer]
    var centerLayers: [Layer] = []
    var surroundLayers: [Layer] = []

    init(name: String, preampDb: Double = 0, layers: [Layer]) {
        self.name = name
        self.preampDb = preampDb
        self.layers = layers
    }

    enum CodingKeys: String, CodingKey {
        case name, preampDb, boostDb, limiter, limiterCeilingDb, layers, centerLayers, surroundLayers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        preampDb = try c.decodeIfPresent(Double.self, forKey: .preampDb) ?? 0
        boostDb = try c.decodeIfPresent(Double.self, forKey: .boostDb) ?? 0
        limiter = try c.decodeIfPresent(Bool.self, forKey: .limiter) ?? true
        limiterCeilingDb = try c.decodeIfPresent(Double.self, forKey: .limiterCeilingDb) ?? -1
        layers = try c.decodeIfPresent([Layer].self, forKey: .layers) ?? []
        centerLayers = try c.decodeIfPresent([Layer].self, forKey: .centerLayers) ?? []
        surroundLayers = try c.decodeIfPresent([Layer].self, forKey: .surroundLayers) ?? []
    }

    static let defaultFreqs: [Double] = [60, 250, 1000, 4000, 12000]

    static func flat(named name: String) -> Profile {
        Profile(name: name, layers: [
            Layer(name: L("Capa 1", "Layer 1"), bands: defaultFreqs.map { Band(freq: $0) })
        ])
    }

    static func preset(_ name: String, gains: [Double]) -> Profile {
        var p = flat(named: name)
        for i in p.layers[0].bands.indices where i < gains.count {
            p.layers[0].bands[i].gain = gains[i]
        }
        return p
    }

    /// Los mismos perfiles de fábrica que Luna Player.
    static let factory: [Profile] = [
        .preset(L("Plano", "Flat"), gains: [0, 0, 0, 0, 0]),
        .preset(L("Graves potentes", "Bass boost"), gains: [8, 4, 0, 0, 0]),
        .preset(L("Agudos brillantes", "Bright treble"), gains: [0, 0, 0, 4, 8]),
        .preset("Vocal", gains: [-3, -1, 4, 3, 0]),
        .preset("Rock", gains: [5, -2, -1, 4, 6]),
        .preset(L("Electrónica", "Electronic"), gains: [7, 1, -2, 3, 6]),
        .preset(L("Acústico", "Acoustic"), gains: [3, 1, 1, 3, 3]),
        .preset(L("Nocturno", "Night"), gains: [2, -1, -3, -4, -5]),
        .preset(L("Juegos: pasos", "Games: footsteps"), gains: [-2, -1, 1, 5, 2]),
    ]

    func layers(for group: ChannelGroup) -> [Layer] {
        switch group {
        case .all: return layers
        case .center: return centerLayers
        case .surround: return surroundLayers
        }
    }

    mutating func setLayers(_ value: [Layer], for group: ChannelGroup) {
        switch group {
        case .all: layers = value
        case .center: centerLayers = value
        case .surround: surroundLayers = value
        }
    }

    func jsonData() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data("{}".utf8)
    }
}
