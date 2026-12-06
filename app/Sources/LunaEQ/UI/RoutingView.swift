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
                    InfoDot(text: L("Cada app puede tener su propio perfil, en todos los dispositivos o solo en el actual. Excluir hace que la app suene directo, sin EQ ni delay (para juegos de ritmo).",
                                    "Each app can have its own profile, on all devices or only on the current one. Exclude makes the app play direct, with no EQ or delay (for rhythm games)."))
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
        let rule = store.settings.apps[app.bundleID]
        let uid = audio.device?.uid
        return HStack(spacing: 12) {
            if let icon = AppInfo.icon(app.bundleID) {
                Image(nsImage: icon).resizable().frame(width: 32, height: 32)
            } else {
                Image(systemName: "app").frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
                    if app.isPlaying { Circle().fill(accent).frame(width: 7, height: 7).help(L("Sonando", "Playing")) }
                }
                Text(rule?.excluded == true ? L("Excluida: suena directo", "Excluded: plays direct")
                     : L("Suena con", "Plays with") + " «\(audio.profileName(forApp: app.bundleID))»")
                    .font(Theme.font(12)).foregroundStyle(Theme.soft)
            }
            Spacer()
            if rule?.excluded != true {
                profileMenu(current: rule?.profile, defaultLabel: L("Como el dispositivo", "Same as device")) {
                    store.assign($0, toApp: app.bundleID, name: app.name)
                }
                if let uid, let dname = audio.device?.name {
                    profileMenu(current: rule?.perDevice[uid], defaultLabel: L("En \(dname): igual", "On \(dname): same")) {
                        store.assign($0, toApp: app.bundleID, name: app.name, onlyDevice: uid)
                    }
                    .help(L("Perfil solo cuando suena por \(dname)", "Profile only when playing through \(dname)"))
                }
                Button {
                    let name = audio.profileName(forApp: app.bundleID)
                    if rule?.profile == nil, rule?.perDevice[uid ?? ""] == nil {
                        store.assign(name, toApp: app.bundleID, name: app.name)
                    }
                    store.select(name)
                    editor.target = .app(bundleID: app.bundleID, name: app.name)
                    editor.layerIndex = 0
                    editor.selectedBand = 0
                    editor.tab = .equalizer
                } label: { Text(L("Editar", "Edit")) }
                    .buttonStyle(PillButtonStyle())
            }
            Toggle(isOn: Binding(get: { rule?.excluded == true },
                                 set: { store.setExcluded($0, app: app.bundleID, name: app.name) })) {
                Label(L("Excluir", "Exclude"), systemImage: "gamecontroller")
            }
            .toggleStyle(.button)
            .help(L("Modo juego: la app suena sin EQ y sin delay añadido.", "Game mode: the app plays with no EQ and no added delay."))
        }
        .font(Theme.font(14))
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
