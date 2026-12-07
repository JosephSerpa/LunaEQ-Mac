import Foundation
import Observation

/// Qué perfil usa cada app. `perDevice` gana sobre `profile` en ese dispositivo.
struct AppRule: Codable, Equatable {
    var profile: String?
    var perDevice: [String: String] = [:]
    /// Modo juego: la app no pasa por Luna EQ (sin EQ y sin delay añadido).
    var excluded = false
    var displayName: String = ""
}

struct DeviceInfo: Codable, Equatable {
    var name: String
    var profile: String?
}

struct Settings: Codable, Equatable {
    var enabled = true
    var autoSave = true
    var globalProfile: String = Profile.factory[0].name
    var devices: [String: DeviceInfo] = [:]
    var apps: [String: AppRule] = [:]
    /// Tamaño de búfer: menos = menos delay, más = más estable.
    var bufferFrames: UInt32 = 256
    var accentHex: String = "C8AF7C"
    /// Evitar cortes en partes bajas: "off", "bluetooth" (solo con audífonos Bluetooth) o "always".
    var keepAliveMode: String = "bluetooth"
    /// Nivel del tono de 25 Hz (dBFS). Más alto = más efectivo con audífonos muy "dormilones".
    var keepAliveDb: Double = -50

    init() {}

    // Tolera archivos de versiones anteriores (campos que faltan toman su valor por defecto).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        autoSave = try c.decodeIfPresent(Bool.self, forKey: .autoSave) ?? d.autoSave
        globalProfile = try c.decodeIfPresent(String.self, forKey: .globalProfile) ?? d.globalProfile
        devices = try c.decodeIfPresent([String: DeviceInfo].self, forKey: .devices) ?? [:]
        apps = try c.decodeIfPresent([String: AppRule].self, forKey: .apps) ?? [:]
        bufferFrames = try c.decodeIfPresent(UInt32.self, forKey: .bufferFrames) ?? d.bufferFrames
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? d.accentHex
        keepAliveMode = try c.decodeIfPresent(String.self, forKey: .keepAliveMode) ?? d.keepAliveMode
        keepAliveDb = try c.decodeIfPresent(Double.self, forKey: .keepAliveDb) ?? d.keepAliveDb
    }
}

/// Perfiles y reglas, guardados en ~/Library/Application Support/LunaEQ.
@MainActor
@Observable
final class ProfileStore {
    private(set) var profiles: [Profile] = []
    var settings = Settings()
    /// Perfil que se está editando en la ventana.
    var editingName: String = Profile.factory[0].name
    /// Cambios sin guardar (con auto-save apagado).
    private(set) var unsaved: Profile?

    /// Cambió el contenido de un perfil: basta con mandarlo a los motores.
    var onProfilesChange: (() -> Void)?
    /// Cambiaron las reglas (qué perfil va dónde, exclusiones, búfer): puede hacer falta rearmar el audio.
    var onRulesChange: (() -> Void)?

    private let folder: URL
    private var saveTask: Task<Void, Never>?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appendingPathComponent("LunaEQ", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Lectura

    func profile(named name: String?) -> Profile? {
        guard let name else { return nil }
        if let u = unsaved, u.name == name { return u }
        return profiles.first { $0.name == name }
    }

    var editing: Profile {
        get { profile(named: editingName) ?? profiles.first ?? Profile.flat(named: L("Plano", "Flat")) }
        set { update(newValue) }
    }

    /// Prioridad: app en este dispositivo > app > dispositivo > global.
    func resolvedProfile(app bundleID: String?, device uid: String?) -> Profile {
        if let bundleID, let rule = settings.apps[bundleID] {
            if let uid, let p = profile(named: rule.perDevice[uid]) { return p }
            if let p = profile(named: rule.profile) { return p }
        }
        if let uid, let p = profile(named: settings.devices[uid]?.profile) { return p }
        return profile(named: settings.globalProfile) ?? Profile.flat(named: L("Plano", "Flat"))
    }

    /// Apps que tienen su propio perfil (y no están excluidas).
    var appsWithProfiles: Set<String> {
        Set(settings.apps.filter { !$0.value.excluded && ($0.value.profile != nil || !$0.value.perDevice.isEmpty) }.keys)
    }

    var excludedApps: Set<String> {
        Set(settings.apps.filter { $0.value.excluded }.keys)
    }

    // MARK: - Edición

    func update(_ p: Profile) {
        if settings.autoSave {
            if let i = profiles.firstIndex(where: { $0.name == p.name }) {
                profiles[i] = p
            } else {
                profiles.append(p)
            }
            unsaved = nil
            scheduleSave()
        } else {
            unsaved = p
        }
        onProfilesChange?()
    }

    func saveUnsaved() {
        guard let u = unsaved else { return }
        if let i = profiles.firstIndex(where: { $0.name == u.name }) { profiles[i] = u } else { profiles.append(u) }
        unsaved = nil
        scheduleSave()
        onProfilesChange?()
    }

    func discardUnsaved() {
        unsaved = nil
        onProfilesChange?()
    }

    func select(_ name: String) {
        unsaved = nil
        editingName = name
        scheduleSave()
        onProfilesChange?()
    }

    func uniqueName(_ base: String) -> String {
        let taken = Set(profiles.map(\.name))
        if !taken.contains(base) { return base }
        var n = 1
        while taken.contains("\(base) (\(n))") { n += 1 }
        return "\(base) (\(n))"
    }

    @discardableResult
    func duplicate(_ name: String, as newName: String? = nil) -> String? {
        guard var p = profile(named: name) else { return nil }
        p.name = uniqueName(newName ?? name)
        profiles.append(p)
        scheduleSave()
        return p.name
    }

    func newProfile() -> String {
        let p = Profile.flat(named: uniqueName(L("Mi perfil", "My profile")))
        profiles.append(p)
        scheduleSave()
        return p.name
    }

    func rename(_ old: String, to new: String) {
        let clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != old, !profiles.contains(where: { $0.name == clean }),
              let i = profiles.firstIndex(where: { $0.name == old }) else { return }
        profiles[i].name = clean
        if settings.globalProfile == old { settings.globalProfile = clean }
        for (k, var d) in settings.devices where d.profile == old {
            d.profile = clean
            settings.devices[k] = d
        }
        for (k, var a) in settings.apps {
            if a.profile == old { a.profile = clean }
            for (uid, name) in a.perDevice where name == old { a.perDevice[uid] = clean }
            settings.apps[k] = a
        }
        if editingName == old { editingName = clean }
        scheduleSave()
        onRulesChange?()
    }

    func delete(_ name: String) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.name == name }
        if settings.globalProfile == name { settings.globalProfile = profiles[0].name }
        for (k, var d) in settings.devices where d.profile == name {
            d.profile = nil
            settings.devices[k] = d
        }
        for (k, var a) in settings.apps {
            if a.profile == name { a.profile = nil }
            a.perDevice = a.perDevice.filter { $0.value != name }
            settings.apps[k] = a
        }
        if editingName == name { editingName = settings.globalProfile }
        scheduleSave()
        onRulesChange?()
    }

    // MARK: - Reglas

    func setSettings(_ change: (inout Settings) -> Void) {
        change(&settings)
        scheduleSave()
        onRulesChange?()
    }

    /// Perfil de un dispositivo (nil = usa el global).
    func assign(_ profile: String?, toDevice uid: String, name: String) {
        setSettings {
            $0.devices[uid] = DeviceInfo(name: name, profile: profile)
        }
    }

    /// Perfil de una app. Con `onlyDevice`, solo cuando suena por ese dispositivo.
    func assign(_ profile: String?, toApp bundleID: String, name: String, onlyDevice uid: String? = nil) {
        setSettings {
            var rule = $0.apps[bundleID] ?? AppRule()
            rule.displayName = name
            if let uid {
                rule.perDevice[uid] = profile
            } else {
                rule.profile = profile
            }
            if rule.profile == nil && rule.perDevice.isEmpty && !rule.excluded {
                $0.apps[bundleID] = nil
            } else {
                $0.apps[bundleID] = rule
            }
        }
    }

    /// Modo juego: la app suena sin pasar por Luna EQ.
    func setExcluded(_ excluded: Bool, app bundleID: String, name: String) {
        setSettings {
            var rule = $0.apps[bundleID] ?? AppRule()
            rule.displayName = name
            rule.excluded = excluded
            if rule.profile == nil && rule.perDevice.isEmpty && !rule.excluded {
                $0.apps[bundleID] = nil
            } else {
                $0.apps[bundleID] = rule
            }
        }
    }

    func rememberDevice(uid: String, name: String) {
        if settings.devices[uid]?.name != name {
            settings.devices[uid] = DeviceInfo(name: name, profile: settings.devices[uid]?.profile)
            scheduleSave()
        }
    }

    // MARK: - Archivo

    private struct Saved: Codable {
        var profiles: [Profile]
        var settings: Settings
        var editingName: String
    }

    private var fileURL: URL { folder.appendingPathComponent("luna-eq.json") }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), !saved.profiles.isEmpty {
            profiles = saved.profiles
            settings = saved.settings
            editingName = saved.editingName
        } else {
            profiles = Profile.factory
            editingName = profiles[0].name
        }
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        let saved = Saved(profiles: profiles, settings: settings, editingName: editingName)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(saved) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Exporta un perfil como archivo .json legible.
    func exportData(_ name: String) -> Data? {
        guard let p = profile(named: name) else { return nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(p)
    }

    func importProfile(_ data: Data) -> String? {
        guard var p = try? JSONDecoder().decode(Profile.self, from: data) else { return nil }
        p.name = uniqueName(p.name.isEmpty ? L("Importado", "Imported") : p.name)
        profiles.append(p)
        scheduleSave()
        return p.name
    }
}
