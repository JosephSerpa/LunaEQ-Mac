import AppKit
import ServiceManagement
import SwiftUI

/// Dispositivos y apps: qué perfil suena dónde, apps excluidas (modo juego), búfer y permisos.
struct RoutingView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    deviceCard
                    generalCard
                }
                appsCard
                devicesCard
            }
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Dispositivo actual

    private var deviceCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: audio.device?.symbol ?? "speaker.slash")
                        .font(.system(size: 30)).foregroundStyle(accent).frame(width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(audio.device?.name ?? L("Sin salida", "No output")).font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
                        if let d = audio.device {
                            Text(String(format: L("%.0f kHz · %d canales", "%.0f kHz · %d channels"), d.sampleRate / 1000, d.channels))
                                .font(Theme.font(14)).foregroundStyle(Theme.soft)
                        }
                    }
                    Spacer()
                }
                if let err = audio.errorMessage {
                    Text(err).font(Theme.font(13)).foregroundStyle(Theme.overload)
                    Button(L("Abrir permisos de audio", "Open audio permissions")) { AudioController.openPrivacySettings() }
                        .buttonStyle(PillButtonStyle())
                } else if audio.running {
                    Text(String(format: L("Delay añadido ≈ %.1f ms", "Added delay ≈ %.1f ms"), audio.latencyMs))
                        .font(Theme.font(16, .medium)).foregroundStyle(accent)
                }
                if audio.device?.isBluetooth == true {
                    Label(L("El Bluetooth añade mucho más delay que el EQ. Para jugar, mejor cable o un DAC.",
                            "Bluetooth adds far more delay than the EQ. For gaming, use a cable or a DAC."),
                          systemImage: "exclamationmark.triangle")
                        .font(Theme.font(13)).foregroundStyle(Theme.soft)
                }
                if let d = audio.device {
                    profileRow(L("Perfil de este dispositivo", "Profile for this device"),
                               current: store.settings.devices[d.uid]?.profile,
                               defaultLabel: L("Global", "Global") + " (\(store.settings.globalProfile))") {
                        store.assign($0, toDevice: d.uid, name: d.name)
                    }
                }
                HStack {
                    Text(L("Evitar cortes en partes bajas", "Prevent dropouts in quiet parts")).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
                    InfoDot(text: L("Muchos audífonos Bluetooth se «duermen» cuando el sonido es muy bajo y se cortan hasta que llega algo fuerte. Luna EQ suma un tono de 25 Hz tan débil que no se oye, para mantenerlos despiertos. Si aún se corta, sube la intensidad.",
                                    "Many Bluetooth headphones \u{201C}fall asleep\u{201D} when the sound is very quiet and cut out until something loud plays. Luna EQ adds a 25 Hz tone so faint you can't hear it to keep them awake. If it still cuts out, raise the strength."))
                    Spacer()
                }
                PillPicker(options: ["off", "bluetooth", "always"], selection: Binding(
                    get: { store.settings.keepAliveMode },
                    set: { v in store.setSettings { $0.keepAliveMode = v } })) {
                    switch $0 {
                    case "off": return L("Apagado", "Off")
                    case "always": return L("Siempre", "Always")
                    default: return L("Solo Bluetooth", "Bluetooth only")
                    }
                }
                if store.settings.keepAliveMode != "off" {
                    PillPicker(options: [-56.0, -50.0, -42.0], selection: Binding(
                        get: { store.settings.keepAliveDb },
                        set: { v in store.setSettings { $0.keepAliveDb = v } })) {
                        switch $0 {
                        case -56: return L("Suave", "Soft")
                        case -42: return L("Fuerte", "Strong")
                        default: return L("Media", "Medium")
                        }
                    }
                    Text(audio.keepAliveActive ? L("Activo en este dispositivo.", "On for this device.") : L("No se usa en este dispositivo.", "Not used on this device."))
                        .font(Theme.font(12)).foregroundStyle(Theme.faint)
                }
                HStack {
                    Text(L("Búfer", "Buffer")).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
                    InfoDot(text: L("Muestras por bloque. Menos = menos delay; si escuchas cortes, sube a 512.",
                                    "Samples per block. Lower = less delay; if you hear dropouts, raise it to 512."))
                    Spacer()
                }
                PillPicker(options: [UInt32(128), 256, 512, 1024], selection: Binding(
                    get: { store.settings.bufferFrames },
                    set: { v in store.setSettings { $0.bufferFrames = v } })) { "\($0)" }
                Text(L("Si no se oye nada: Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema → activa Luna EQ.",
                       "If you hear nothing: System Settings → Privacy & Security → Screen & System Audio Recording → enable Luna EQ."))
                    .font(Theme.font(12)).foregroundStyle(Theme.faint)
            }
        }
    }

    // MARK: - General

    private var generalCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("General", "General")).font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
                Toggle(L("Luna EQ encendido", "Luna EQ on"), isOn: Binding(
                    get: { store.settings.enabled }, set: { audio.setEnabled($0) }))
                    .toggleStyle(.switch)
                profileRow(L("Perfil global", "Global profile"), current: store.settings.globalProfile, defaultLabel: nil) { name in
                    if let name { store.setSettings { $0.globalProfile = name } }
                }
                Text(L("Orden: perfil de la app en este dispositivo → perfil de la app → perfil del dispositivo → global.",
                       "Order: app profile on this device → app profile → device profile → global."))
                    .font(Theme.font(12)).foregroundStyle(Theme.faint)
                LoginToggle()
                HStack {
                    Text(L("Color de acento", "Accent color")).font(Theme.font(15)).foregroundStyle(Theme.soft)
                    Spacer()
                    ColorPicker("", selection: Binding(
                        get: { Color(hexString: store.settings.accentHex) },
                        set: { c in store.setSettings { $0.accentHex = c.hexString } }), supportsOpacity: false)
                        .labelsHidden()
                    Button(L("Dorado", "Gold")) { store.setSettings { $0.accentHex = "C8AF7C" } }.buttonStyle(PillButtonStyle())
                }
            }
            .font(Theme.font(15))
        }
        .frame(width: 420)
    }

    // MARK: - Apps

    private var appsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("Apps", "Apps")).font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
                    InfoDot(text: L("Elige el perfil de cada app. En ⋯ están las opciones extra: perfil solo en este dispositivo, modo juego (sin EQ ni delay) y editar.",
                                    "Pick each app's profile. ⋯ has the extras: profile only on this device, game mode (no EQ or delay) and edit."))
                    Spacer()
                    Button { audio.refreshApps() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain)
                }
                if audio.apps.isEmpty {
                    Text(L("Cuando una app reproduzca sonido aparecerá aquí.", "Apps appear here when they play sound."))
                        .font(Theme.font(14)).foregroundStyle(Theme.soft)
                }
                ForEach(audio.apps) { app in
                    appRow(app)
                    if app.id != audio.apps.last?.id { Divider().overlay(Theme.cardStroke) }
                }
            }
        }
    }

    private func appRow(_ app: AppAudio) -> some View {
        HStack(spacing: 14) {
            AppIconView(bundleID: app.bundleID, size: 34)
            Text(app.name).font(Theme.font(17, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            if app.isPlaying {
                Image(systemName: "waveform").font(.system(size: 12, weight: .semibold)).foregroundStyle(accent)
                    .help(L("Sonando ahora", "Playing now"))
            }
            Spacer()
            AppProfileMenu(app: app)
            AppMoreMenu(app: app)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Dispositivos conocidos

    private var devicesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("Dispositivos", "Devices")).font(Theme.font(22, .semibold)).foregroundStyle(Theme.ink)
                Text(L("Al conectar uno de estos, su perfil se pone solo.", "When one of these connects, its profile switches on by itself."))
                    .font(Theme.font(13)).foregroundStyle(Theme.soft)
                ForEach(store.settings.devices.sorted(by: { $0.value.name < $1.value.name }), id: \.key) { entry in
                    let uid = entry.key, info = entry.value
                    HStack {
                        Image(systemName: uid == audio.device?.uid ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(uid == audio.device?.uid ? accent : Theme.faint)
                        Text(info.name).font(Theme.font(15)).foregroundStyle(Theme.ink)
                        Spacer()
                        profileMenu(current: info.profile, defaultLabel: L("Global", "Global")) {
                            store.assign($0, toDevice: uid, name: info.name)
                        }
                        Button {
                            store.setSettings { $0.devices[uid] = nil }
                        } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(Theme.faint)
                            .help(L("Olvidar", "Forget"))
                    }
                }
            }
        }
    }

    // MARK: - Piezas

    private func profileRow(_ title: String, current: String?, defaultLabel: String?, set: @escaping (String?) -> Void) -> some View {
        HStack {
            Text(title).font(Theme.font(15)).foregroundStyle(Theme.soft)
            Spacer()
            profileMenu(current: current, defaultLabel: defaultLabel, set: set)
        }
    }

    private func profileMenu(current: String?, defaultLabel: String?, set: @escaping (String?) -> Void) -> some View {
        Menu {
            if let defaultLabel {
                Button(defaultLabel) { set(nil) }
                Divider()
            }
            ForEach(store.profiles) { p in
                Button { set(p.name) } label: {
                    if p.name == current { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(current ?? defaultLabel ?? "—").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .font(Theme.font(14, .medium))
            .foregroundStyle(current == nil ? Theme.soft : accent)
            .padding(.horizontal, 14).frame(height: 32)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

/// Abrir Luna EQ al iniciar sesión.
struct LoginToggle: View {
    @Local private var on = SMAppService.mainApp.status == .enabled
    var body: some View {
        Toggle(L("Abrir al iniciar sesión", "Open at login"), isOn: Binding(get: { on }, set: { v in
            do {
                if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                on = v
            } catch {
                on = SMAppService.mainApp.status == .enabled
            }
        }))
        .toggleStyle(.switch)
    }
}
