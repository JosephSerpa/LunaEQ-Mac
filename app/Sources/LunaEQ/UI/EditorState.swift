import Foundation
import Observation

enum EditorMode: Hashable { case parametric, pen }

enum MainTab: Hashable { case equalizer, routing }

/// A quién se le asigna el perfil elegido arriba.
enum EditTarget: Equatable {
    case device
    case app(bundleID: String, name: String)
}

/// Estado de la ventana: qué capa, qué punto y qué zoom se están viendo.
@MainActor
@Observable
final class EditorState {
    var tab: MainTab = .equalizer
    var target: EditTarget = .device
    var group: ChannelGroup = .all
    var layerIndex = 0
    var selectedBand = 0
    /// Zoom de la gráfica (Hz).
    var zoomLo = EQMath.minHz
    var zoomHi = EQMath.maxHz
    /// Respuesta real de los biquads (cuando hay Pen, Multiply u Over), calculada aparte.
    var realized: [Double]?

    /// Al pasar una capa de Parametric a Pen se guardan sus puntos originales. Si se vuelve
    /// a Parametric sin mover las anclas, se recuperan tal cual (sin aproximar de nuevo).
    var penOrigin: [UUID: (anchors: [PenAnchor], bands: [Band])] = [:]

    static let maxBands = 16
    static let graphPoints = 220

    private var realizedTask: Task<Void, Never>?

    /// Calcula la respuesta real un momento después de dejar de editar (el ajuste tarda unos ms).
    func scheduleRealized(for profile: Profile) {
        realizedTask?.cancel()
        let needs = profile.layers.contains { $0.enabled && ($0.kind == .pen || ($0.blend == .multiply || $0.blend == .over)) }
        guard needs else {
            realized = nil
            return
        }
        let lo = zoomLo, hi = zoomHi, n = Self.graphPoints
        realizedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let curve = await Task.detached(priority: .userInitiated) {
                EQMath.profileCurve(profile, freqs: EQMath.logFreqs(n, from: lo, to: hi), realized: true)
            }.value
            guard !Task.isCancelled else { return }
            self?.realized = curve
        }
    }
}

extension ProfileStore {
    /// Edita el perfil que se ve en la ventana.
    func edit(_ change: (inout Profile) -> Void) {
        var p = editing
        change(&p)
        editing = p
    }
}

extension Profile {
    func clampedLayerIndex(_ i: Int, group: ChannelGroup) -> Int {
        let n = layers(for: group).count
        return n == 0 ? 0 : min(max(i, 0), n - 1)
    }
}
