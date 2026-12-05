import AppKit
import SwiftUI

/// Ventanita de la barra de menú: encendido, dispositivo, perfil y una mini curva.
struct MenuBarView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let accent = Color(hexString: store.settings.accentHex)
        let profile = audio.currentProfile
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Luna EQ").font(Theme.title(24)).foregroundStyle(Theme.ink)
                Spacer()
                Toggle("", isOn: Binding(get: { store.settings.enabled }, set: { audio.setEnabled($0) }))
                    .toggleStyle(.switch).labelsHidden().tint(accent)
            }
            HStack(spacing: 8) {
                Image(systemName: audio.device?.symbol ?? "speaker.slash").foregroundStyle(accent)
                Text(audio.device?.name ?? "—").font(Theme.font(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                if audio.running {
                    Text(String(format: "≈ %.1f ms", audio.latencyMs)).font(Theme.font(12)).foregroundStyle(Theme.soft)
                }
            }
            MiniCurve(profile: profile, accent: accent, on: store.settings.enabled)
                .frame(height: 64)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
            if let d = audio.device {
                Menu {
                    Button(L("Global", "Global") + " (\(store.settings.globalProfile))") { store.assign(nil, toDevice: d.uid, name: d.name) }
                    Divider()
                    ForEach(store.profiles) { p in
                        Button(p.name) { store.assign(p.name, toDevice: d.uid, name: d.name) }
                    }
                } label: {
                    HStack {
                        Text(L("Perfil", "Profile")).foregroundStyle(Theme.soft)
                        Text(profile.name).foregroundStyle(accent).fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "chevron.down")
                    }
                    .font(Theme.font(15))
                    .padding(.horizontal, 14).frame(height: 40)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
            }
            if let err = audio.errorMessage {
                Text(err).font(Theme.font(12)).foregroundStyle(Theme.overload)
            }
            HStack {
                Button(L("Abrir Luna EQ", "Open Luna EQ")) {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(PillButtonStyle())
                Spacer()
                Button(L("Salir", "Quit")) { NSApp.terminate(nil) }
                    .buttonStyle(.plain).foregroundStyle(Theme.soft).font(Theme.font(14))
            }
        }
        .padding(18)
        .frame(width: 320)
        .background(Theme.background)
        .environment(\.accent, accent)
        .preferredColorScheme(.dark)
    }
}

struct MiniCurve: View {
    let profile: Profile
    let accent: Color
    let on: Bool

    var body: some View {
        Canvas { ctx, size in
            let freqs = EQMath.logFreqs(80)
            let c = EQMath.profileCurve(profile, freqs: freqs)
            let mid = size.height / 2
            var p = Path()
            for (i, v) in c.enumerated() {
                let pt = CGPoint(x: CGFloat(i) / CGFloat(c.count - 1) * size.width,
                                 y: mid - CGFloat(min(max(v, -20), 20) / 20) * (mid - 6) * (on ? 1 : 0.25))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: mid))
            zero.addLine(to: CGPoint(x: size.width, y: mid))
            ctx.stroke(zero, with: .color(Theme.ink.opacity(0.2)), lineWidth: 1)
            ctx.stroke(p, with: .color(accent.opacity(on ? 1 : 0.4)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }
}
