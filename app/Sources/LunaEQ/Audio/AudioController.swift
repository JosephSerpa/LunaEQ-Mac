import AppKit
import CoreAudio
import Foundation
import Observation
import os

/// Una app que está usando audio, para la lista de "Dispositivos y apps".
struct AppAudio: Identifiable, Equatable {
    let bundleID: String
    var name: String
    var processes: [AudioObjectID]
    var isPlaying: Bool
    var id: String { bundleID }
}

/// Arma el grafo de audio según el dispositivo, las apps que suenan y las reglas,
/// y le pasa a cada motor el perfil que le toca.
@MainActor
@Observable
final class AudioController {
    private(set) var device: OutputDevice?
    private(set) var apps: [AppAudio] = []
    private(set) var running = false
    private(set) var latencyMs: Double = 0
    private(set) var errorMessage: String?
    private(set) var needsPermission = false
    /// Pico de salida (dB) para el aviso de saturación.
    private(set) var peakDb: Float = -120

    private let store: ProfileStore
    private var graph: TapGraph?
    private var engines: [String: DSPEngine] = [:]
    private var tappedApps: [String: [AudioObjectID]] = [:]
    private var stopListening: [() -> Void] = []
    private var deviceListener: (() -> Void)?
    private var meterTimer: Timer?
    private var cachedOwnProcess = AudioObjectID(kAudioObjectUnknown)
    /// El proceso de Luna EQ: el tap global siempre lo excluye para no capturarse a sí mismo.
    private var ownProcess: AudioObjectID {
        if cachedOwnProcess == kAudioObjectUnknown {
            cachedOwnProcess = CA.processObject(pid: ProcessInfo.processInfo.processIdentifier)
        }
        return cachedOwnProcess
    }

    static let globalKey = "global"

    init(store: ProfileStore) {
        self.store = store
        store.onProfilesChange = { [weak self] in self?.pushProfiles() }
        store.onRulesChange = { [weak self] in self?.rebuild(reason: "settings") }
        stopListening.append(CA.listen(CA.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            Task { @MainActor in self?.rebuild(reason: "device") }
        })
        stopListening.append(CA.listen(CA.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
            Task { @MainActor in self?.processesChanged() }
        })
        refreshApps()
        rebuild(reason: "start")
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    // MARK: - Estado

    var currentProfile: Profile {
        store.resolvedProfile(app: nil, device: device?.uid)
    }

    func profileName(forApp bundleID: String) -> String {
        store.resolvedProfile(app: bundleID, device: device?.uid).name
    }

    // MARK: - Grafo

    private typealias Plan = (deviceUID: String, apps: [String: [AudioObjectID]], excluded: [AudioObjectID], buffer: UInt32, multichannel: Bool)
    private var lastPlan: Plan?

    func rebuild(reason: String) {
        let newDevice = OutputDevice.current()
        lunaLog("rebuild (\(reason)): salida \(newDevice?.name ?? "ninguna"), \(newDevice?.channels ?? 0) canales, \(newDevice?.sampleRate ?? 0) Hz, encendido \(store.settings.enabled)")
        if let d = newDevice { store.rememberDevice(uid: d.uid, name: d.name) }

        guard store.settings.enabled, let out = newDevice else {
            teardown()
            device = newDevice
            return
        }

        // Apps con perfil propio que tienen procesos de audio, y apps excluidas (modo juego).
        let withProfile = store.appsWithProfiles
        let excluded = store.excludedApps
        var appProcs: [String: [AudioObjectID]] = [:]
        var excludedProcs: [AudioObjectID] = [ownProcess].filter { $0 != kAudioObjectUnknown }
        for p in AudioProcess.all() {
            let b = p.appBundleID
            if excluded.contains(b) || excluded.contains(p.bundleID) {
                excludedProcs.append(p.objectID)
            } else if withProfile.contains(b) {
                appProcs[b, default: []].append(p.objectID)
            }
        }
        let multichannel = out.channels > 2
        let plan: Plan = (deviceUID: out.uid, apps: appProcs, excluded: excludedProcs.sorted(),
                          buffer: store.settings.bufferFrames, multichannel: multichannel)
        if let last = lastPlan, graph != nil, last.deviceUID == plan.deviceUID, last.apps == plan.apps,
           last.excluded == plan.excluded, last.buffer == plan.buffer, last.multichannel == plan.multichannel, device == out {
            pushProfiles()
            return
        }

        teardown()
        device = out

        var sources: [TapSource] = []
        let globalExcluded = excludedProcs + appProcs.values.flatMap { $0 }
        sources.append(TapSource(key: Self.globalKey, kind: .global(excluding: globalExcluded, multichannel: multichannel),
                                 engine: engine(for: Self.globalKey)))
        for (bundle, procs) in appProcs.sorted(by: { $0.key < $1.key }) {
            sources.append(TapSource(key: bundle, kind: .app(processes: procs), engine: engine(for: bundle)))
        }
        tappedApps = appProcs
        pushProfiles()

        do {
            let g = try TapGraph(output: out, sources: sources, bufferFrames: store.settings.bufferFrames)
            try g.start()
            graph = g
            running = true
            errorMessage = nil
            needsPermission = false
            latencyMs = g.addedLatencyMs
            lunaLog("audio en marcha: \(sources.count) fuentes, delay añadido ≈ \(String(format: "%.2f", latencyMs)) ms, propio \(ownProcess)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak g] in
                if let g { lunaLog("diagnóstico: \(g.diagnostics)") }
            }
            lastPlan = plan
            watchDevice(out)
            // La primera vez, el proceso propio recién aparece al arrancar el audio:
            // se rearma enseguida para que el tap global lo excluya.
            if !excludedProcs.contains(ownProcess), ownProcess != kAudioObjectUnknown {
                lastPlan = nil
                rebuild(reason: "self")
                return
            }
        } catch let e as CAError {
            lunaLog("ERROR: \(e.localizedDescription)")
            graph = nil
            running = false
            errorMessage = e.localizedDescription
            // Sin permiso de captura de audio, crear el tap falla.
            needsPermission = e.what.contains("tap")
        } catch {
            lunaLog("ERROR: \(error.localizedDescription)")
            graph = nil
            running = false
            errorMessage = error.localizedDescription
        }
        engines = engines.filter { $0.key == Self.globalKey || appProcs[$0.key] != nil }
    }

    private func teardown() {
        graph?.stop()
        graph = nil
        running = false
        lastPlan = nil
        deviceListener?()
        deviceListener = nil
    }

    private func engine(for key: String) -> DSPEngine {
        if let e = engines[key] { return e }
        let e = DSPEngine(sampleRate: device?.sampleRate ?? 48_000)
        engines[key] = e
        return e
    }

    /// Si cambia la frecuencia de muestreo del DAC, se rearma todo.
    private func watchDevice(_ d: OutputDevice) {
        deviceListener?()
        deviceListener = CA.listen(d.id, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            Task { @MainActor in
                self?.lastPlan = nil
                self?.rebuild(reason: "rate")
            }
        }
    }

    private let pushQueue = DispatchQueue(label: "luna.eq.push", qos: .userInitiated)
    private let pushGeneration = OSAllocatedUnfairLock(initialState: 0)

    /// Manda a cada motor el perfil que le toca (sin rearmar el grafo).
    /// Corre fuera del hilo principal: ajustar una curva dibujada tarda unos milisegundos.
    /// Si llegan muchos cambios seguidos (arrastrando un punto), solo se aplica el último.
    /// ¿Va el tono para mantener despierto al dispositivo actual?
    var keepAliveActive: Bool {
        switch store.settings.keepAliveMode {
        case "always": return true
        case "bluetooth": return device?.isBluetooth == true
        default: return false
        }
    }

    func pushProfiles() {
        // El tono va solo en el motor global (si fuera en cada app, se sumaría varias veces).
        engines[Self.globalKey]?.setKeepAlive(db: keepAliveActive ? store.settings.keepAliveDb : nil)
        let uid = device?.uid
        var work: [(DSPEngine, Profile)] = []
        if let g = engines[Self.globalKey] { work.append((g, store.resolvedProfile(app: nil, device: uid))) }
        for (bundle, e) in engines where bundle != Self.globalKey {
            work.append((e, store.resolvedProfile(app: bundle, device: uid)))
        }
        let lock = pushGeneration
        let gen = lock.withLock { value -> Int in
            value += 1
            return value
        }
        pushQueue.async {
            guard lock.withLock({ $0 }) == gen else { return }
            for (e, p) in work {
                e.setProfile(p)
                e.collect()
            }
        }
    }

    /// Una app empezó o dejó de usar audio: se rearma solo si cambia el plan
    /// (rebuild compara con el plan anterior y, si es igual, solo actualiza perfiles).
    private func processesChanged() {
        refreshApps()
        rebuild(reason: "processes")
    }

    func refreshApps() {
        var byApp: [String: AppAudio] = [:]
        for p in AudioProcess.all() where p.objectID != ownProcess {
            let b = p.appBundleID
            // Solo apps de verdad: los procesos internos del sistema no se muestran.
            guard AppInfo.isUserApp(b) || store.settings.apps[b] != nil else { continue }
            var a = byApp[b] ?? AppAudio(bundleID: b, name: AppInfo.name(b), processes: [], isPlaying: false)
            a.processes.append(p.objectID)
            a.isPlaying = a.isPlaying || p.isPlaying
            byApp[b] = a
        }
        // También las apps con regla que no están abiertas, para poder editarlas.
        for (b, rule) in store.settings.apps where byApp[b] == nil {
            byApp[b] = AppAudio(bundleID: b, name: rule.displayName.isEmpty ? AppInfo.name(b) : rule.displayName,
                                processes: [], isPlaying: false)
        }
        let sorted = byApp.values.sorted { ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased()) }
        if sorted != apps { apps = sorted }
    }

    private var tickCount = 0

    /// Medidor y lista de apps. Solo trabaja si hay algo a la vista (ventana o menú abiertos):
    /// con todo cerrado, el audio sigue igual pero la app no gasta CPU en la interfaz.
    private func tick() {
        // La ventanita del ícono en la barra (NSStatusBarWindow) siempre está visible: no cuenta.
        guard NSApp.windows.contains(where: {
            $0.isVisible && $0.alphaValue > 0 && !String(describing: type(of: $0)).contains("StatusBar")
        }) else { return }
        tickCount &+= 1
        var peak: Float = -120
        if running {
            for e in engines.values { peak = max(peak, e.takePeakDb()) }
        }
        // Solo se avisa a la pantalla si el cambio se nota (o cruza el aviso de saturación).
        let clipNow = peak > -0.3, clipBefore = peakDb > -0.3
        if abs(peak - peakDb) >= 1 || clipNow != clipBefore { peakDb = peak }
        // Algunas apps solo marcan "reproduciendo" sin cambiar la lista de procesos: cada 4 s.
        if tickCount % 20 == 0 { refreshApps() }
    }

    func setEnabled(_ on: Bool) {
        store.setSettings { $0.enabled = on }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
