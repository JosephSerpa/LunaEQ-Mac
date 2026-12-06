import AppKit
import SwiftUI

/// Menú de la barra superior (ícono de luna): ajustes rápidos sin abrir la ventana.
/// Encendido, dispositivo y delay, curva actual, cambio de perfil con un toque,
/// preamp y el perfil de las apps que están sonando.
struct MenuBarView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(EditorState.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let accent = Color(hexString: store.settings.accentHex)
        let on = store.settings.enabled
        let profile = audio.currentProfile
        VStack(alignment: .leading, spacing: 16) {
            header(accent: accent, on: on)

            // Curva que suena ahora, con el nombre del perfil encima.
            ZStack(alignment: .topLeading) {
                MiniCurve(profile: profile, accent: accent, on: on)
                    .frame(height: 78)
                    .padding(.top, 14)
                Text(profile.name.uppercased())
                    .font(Theme.font(12, .semibold)).foregroundStyle(accent)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))

            if let d = audio.device {
                section(L("Perfil para \(d.name)", "Profile for \(d.name)"))
                FlowLayout(spacing: 8) {
                    ForEach(store.profiles) { p in
                        let active = p.name == profile.name
                        Text(p.name)
                            .font(Theme.font(13, active ? .semibold : .regular))
                            .foregroundStyle(active ? Theme.dark : Theme.ink)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Capsule().fill(active ? accent : Color.white.opacity(0.06)))
                            .overlay(Capsule().stroke(active ? .clear : Theme.cardStroke, lineWidth: 1))
                            .contentShape(Capsule())
                            .onTapGesture { store.assign(p.name, toDevice: d.uid, name: d.name) }
                    }
                }
                .opacity(on ? 1 : 0.5)

                HStack {
                    section("Preamp")
                    Spacer()
                    Text(formatDb(profile.preampDb)).font(Theme.font(13, .medium)).foregroundStyle(accent).monospacedDigit()
                }
                LunaSlider(value: Binding(get: { profile.preampDb }, set: { v in
                    var p = profile
                    p.preampDb = v
                    store.update(p)
                }), range: -20...20, centered: true, step: 0.5)
                .opacity(on ? 1 : 0.5)
            }

            let playing = audio.apps.filter(\.isPlaying)
            if !playing.isEmpty {
                section(L("Sonando ahora", "Playing now"))
                VStack(spacing: 8) {
                    ForEach(playing.prefix(4)) { app in
                        HStack(spacing: 10) {
                            AppIconView(bundleID: app.bundleID, size: 22)
                            Text(app.name).font(Theme.font(14, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer()
                            AppProfileMenu(app: app, compact: true)
                        }
                    }
                }
            }

            if let err = audio.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.font(12)).foregroundStyle(Theme.overload)
            }

            Divider().overlay(Theme.cardStroke)
            HStack(spacing: 8) {
                Button {
                    editor.tab = .equalizer
                    openMain()
                } label: { Label(L("Ecualizador", "Equalizer"), systemImage: "slider.horizontal.3") }
                    .buttonStyle(PillButtonStyle())
                Button {
                    editor.tab = .routing
                    openMain()
                } label: { Label(L("Ajustes", "Settings"), systemImage: "gearshape") }
                    .buttonStyle(PillButtonStyle())
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power.circle") }
                    .buttonStyle(.plain).font(.system(size: 18)).foregroundStyle(Theme.soft)
                    .help(L("Salir de Luna EQ", "Quit Luna EQ"))
            }
        }
        .padding(18)
        .frame(width: 350)
        .background(Theme.background)
        .environment(\.accent, accent)
        .preferredColorScheme(.dark)
    }

    private func header(accent: Color, on: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "moon.fill")
                .font(.system(size: 18))
                .foregroundStyle(on ? Theme.dark : Theme.soft)
                .frame(width: 40, height: 40)
                .background(Circle().fill(on ? accent : Color.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 1) {
                Text("Luna EQ").font(Theme.title(22)).foregroundStyle(Theme.ink)
                HStack(spacing: 5) {
                    Image(systemName: audio.device?.symbol ?? "speaker.slash")
                    Text(statusLine(on: on)).lineLimit(1)
                }
                .font(Theme.font(12)).foregroundStyle(Theme.soft)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { on }, set: { audio.setEnabled($0) }))
                .toggleStyle(.switch).labelsHidden().tint(accent)
        }
    }

    private func statusLine(on: Bool) -> String {
        let name = audio.device?.name ?? L("Sin salida", "No output")
        guard on else { return name + " · " + L("apagado", "off") }
        guard audio.running else { return name }
        return name + String(format: " · %.1f ms", audio.latencyMs)
    }

    private func section(_ title: String) -> some View {
        Text(title).font(Theme.font(13, .semibold)).foregroundStyle(Theme.soft)
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MiniCurve: View {
    let profile: Profile
    let accent: Color
    let on: Bool

    var body: some View {
        Canvas { ctx, size in
            let freqs = EQMath.logFreqs(90)
            let c = EQMath.profileCurve(profile, freqs: freqs)
            let mid = size.height / 2
            var line = Path()
            for (i, v) in c.enumerated() {
                let pt = CGPoint(x: CGFloat(i) / CGFloat(c.count - 1) * size.width,
                                 y: mid - CGFloat(min(max(v, -20), 20) / 20) * (mid - 6) * (on ? 1 : 0.25))
                if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }
            var fill = line
            fill.addLine(to: CGPoint(x: size.width, y: mid))
            fill.addLine(to: CGPoint(x: 0, y: mid))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(on ? 0.4 : 0.12), accent.opacity(0.02)]),
                                                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: mid))
            zero.addLine(to: CGPoint(x: size.width, y: mid))
            ctx.stroke(zero, with: .color(Theme.ink.opacity(0.18)), lineWidth: 1)
            ctx.stroke(line, with: .color(accent.opacity(on ? 1 : 0.4)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }
}
