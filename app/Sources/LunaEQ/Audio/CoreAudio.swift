import AppKit
import AudioToolbox
import CoreAudio
import Foundation

struct CAError: LocalizedError {
    let what: String
    let status: OSStatus
    var errorDescription: String? { "\(what) (OSStatus \(status))" }
}

@inline(__always)
func check(_ status: OSStatus, _ what: @autoclosure () -> String) throws {
    if status != noErr { throw CAError(what: what(), status: status) }
}

/// Lectura de propiedades de Core Audio.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T {
        var addr = address(selector, scope)
        var v = value
        var size = UInt32(MemoryLayout<T>.size)
        let st = AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &v)
        return st == noErr ? v : value
    }

    @discardableResult
    static func set<T>(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: T) -> OSStatus {
        var addr = address(selector, scope)
        var v = value
        return AudioObjectSetPropertyData(obj, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = address(selector, scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let st = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0)
        }
        guard st == noErr, let s = value?.takeRetainedValue() else { return nil }
        return s as String
    }

    static func objects(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// Canales de un dispositivo en un sentido (entrada o salida).
    static func channels(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Objeto de proceso de Core Audio para un PID (kAudioObjectUnknown si nunca usó audio).
    static func processObject(pid: pid_t) -> AudioObjectID {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &obj)
        return st == noErr ? obj : AudioObjectID(kAudioObjectUnknown)
    }

    /// Escucha una propiedad. Devuelve una función para dejar de escuchar.
    static func listen(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       queue: DispatchQueue = .main, _ block: @escaping () -> Void) -> () -> Void {
        var addr = address(selector, scope)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in block() }
        AudioObjectAddPropertyListenerBlock(obj, &addr, queue, listener)
        return {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(obj, &a, queue, listener)
        }
    }
}

/// Un dispositivo de salida.
struct OutputDevice: Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let channels: Int
    let sampleRate: Double
    let transport: UInt32

    static func current() -> OutputDevice? {
        let id = CA.get(CA.system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
        return id == kAudioObjectUnknown ? nil : OutputDevice(id: id)
    }

    init?(id: AudioObjectID) {
        guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        self.id = id
        self.uid = uid
        name = CA.string(id, kAudioObjectPropertyName) ?? uid
        channels = max(1, CA.channels(id, kAudioObjectPropertyScopeOutput))
        sampleRate = CA.get(id, kAudioDevicePropertyNominalSampleRate, default: Float64(48_000))
        transport = CA.get(id, kAudioDevicePropertyTransportType, default: UInt32(0))
    }

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeUSB: return "cable.connector"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "hifispeaker"
        }
    }

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

/// Un proceso que usa audio.
struct AudioProcess: Identifiable, Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isPlaying: Bool
    var id: AudioObjectID { objectID }

    /// Las apps suelen sonar desde procesos auxiliares (com.google.Chrome.helper…):
    /// se agrupan bajo el bundle de la app principal.
    var appBundleID: String {
        if let app = NSRunningApplication(processIdentifier: pid), let b = app.bundleIdentifier, !b.contains(".helper") {
            return b
        }
        // Safari y Mail suenan desde procesos de WebKit: se agrupan bajo Safari.
        if bundleID.hasPrefix("com.apple.WebKit") { return "com.apple.Safari" }
        for suffix in [".helper", ".Helper"] {
            if let r = bundleID.range(of: suffix) { return String(bundleID[..<r.lowerBound]) }
        }
        return bundleID
    }

    static func all() -> [AudioProcess] {
        CA.objects(CA.system, kAudioHardwarePropertyProcessObjectList).compactMap { obj in
            let pid = CA.get(obj, kAudioProcessPropertyPID, default: pid_t(-1))
            guard pid > 0 else { return nil }
            let bundle = CA.string(obj, kAudioProcessPropertyBundleID) ?? "pid.\(pid)"
            let playing = CA.get(obj, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) != 0
            return AudioProcess(objectID: obj, pid: pid, bundleID: bundle, isPlaying: playing)
        }
    }
}

/// Nombre e ícono de una app a partir de su bundle ID. Se guardan en memoria:
/// buscarlos en disco cada vez que se refresca la lista gasta CPU.
@MainActor
enum AppInfo {
    private static var urls: [String: URL?] = [:]
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]

    private static func url(_ bundleID: String) -> URL? {
        if let cached = urls[bundleID] { return cached }
        let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        urls[bundleID] = u
        return u
    }

    /// Las de /Applications, ~/Applications y /System/Applications (Música, Safari…);
    /// no los servicios de /System/Library, que también son .app pero el usuario no abre.
    static func isUserApp(_ bundleID: String) -> Bool {
        guard let path = url(bundleID)?.path else { return false }
        // Safari puede estar en /System/Cryptexes/App/System/Applications: basta con «/Applications/».
        return path.contains("/Applications/") && !path.hasPrefix("/System/Library/")
    }

    static func name(_ bundleID: String) -> String {
        if let n = names[bundleID] { return n }
        let n = url(bundleID).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
        names[bundleID] = n
        return n
    }

    /// Ícono reducido a 64×64 (el original trae versiones de hasta 1024 px).
    static func icon(_ bundleID: String) -> NSImage? {
        if let i = icons[bundleID] { return i }
        guard let u = url(bundleID) else { return nil }
        let full = NSWorkspace.shared.icon(forFile: u.path)
        let size = NSSize(width: 64, height: 64)
        let small = NSImage(size: size, flipped: false) { rect in
            full.draw(in: rect)
            return true
        }
        // Se dibuja una vez y se guarda solo el resultado.
        if let rep = small.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let img = NSImage(cgImage: rep, size: size)
            icons[bundleID] = img
            return img
        }
        return full
    }
}
