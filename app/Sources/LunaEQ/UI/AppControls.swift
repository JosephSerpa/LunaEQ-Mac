import AppKit
import SwiftUI

/// Ícono de una app por su bundle ID (o un ícono genérico).
struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 28

    var body: some View {
        if let icon = AppInfo.icon(bundleID) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").font(.system(size: size * 0.6)).foregroundStyle(Theme.soft)
                .frame(width: size, height: size)
        }
    }
}

/// Píldora con el perfil de una app; al tocarla se elige otro.
struct AppProfileMenu: View {
    let app: AppAudio
    var compact = false
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(\.accent) private var accent

    var body: some View {
        let rule = store.settings.apps[app.bundleID]
        let uid = audio.device?.uid
        let own = uid.flatMap { rule?.perDevice[$0] } ?? rule?.profile
        Menu {
            Button(L("Como el dispositivo", "Same as device")) { store.assign(nil, toApp: app.bundleID, name: app.name) }
            Divider()
            ForEach(store.profiles) { p in
                Button { store.assign(p.name, toApp: app.bundleID, name: app.name) } label: {
                    if p.name == rule?.profile { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if rule?.excluded == true {
                    Image(systemName: "gamecontroller.fill")
                    Text(L("Sin EQ", "No EQ"))
                } else {
                    Text(own ?? L("Como el dispositivo", "Same as device")).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(Theme.font(compact ? 13 : 14, .medium))
            .foregroundStyle(own != nil || rule?.excluded == true ? accent : Theme.soft)
            .padding(.horizontal, compact ? 10 : 14).frame(height: compact ? 26 : 32)
            .background(Capsule().fill(own != nil ? accent.opacity(0.14) : Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(own != nil ? accent.opacity(0.5) : Theme.cardStroke, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(rule?.excluded == true)
    }
}

/// Botón ⋯ con lo avanzado de una app: perfil solo en este dispositivo, modo juego, editar, restablecer.
struct AppMoreMenu: View {
    let app: AppAudio
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(EditorState.self) private var editor

    var body: some View {
        let rule = store.settings.apps[app.bundleID]
        Menu {
            if let uid = audio.device?.uid, let dname = audio.device?.name {
                Menu(L("Perfil solo en \(dname)", "Profile only on \(dname)")) {
                    Button(L("Igual que siempre", "Same as always")) { store.assign(nil, toApp: app.bundleID, name: app.name, onlyDevice: uid) }
                    Divider()
                    ForEach(store.profiles) { p in
                        Button { store.assign(p.name, toApp: app.bundleID, name: app.name, onlyDevice: uid) } label: {
                            if p.name == rule?.perDevice[uid] { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                        }
                    }
                }
            }
            Button {
                store.setExcluded(!(rule?.excluded ?? false), app: app.bundleID, name: app.name)
            } label: {
                Label(rule?.excluded == true ? L("Quitar modo juego", "Turn off game mode") : L("Modo juego (sin EQ ni delay)", "Game mode (no EQ or delay)"),
                      systemImage: "gamecontroller")
            }
            Button {
                let name = audio.profileName(forApp: app.bundleID)
                if rule?.profile == nil { store.assign(name, toApp: app.bundleID, name: app.name) }
                store.select(name)
                editor.target = .app(bundleID: app.bundleID, name: app.name)
                editor.layerIndex = 0
                editor.selectedBand = 0
                editor.tab = .equalizer
            } label: { Label(L("Editar su perfil", "Edit its profile"), systemImage: "slider.horizontal.3") }
            if rule != nil {
                Divider()
                Button(L("Restablecer esta app", "Reset this app"), role: .destructive) {
                    store.setSettings { $0.apps[app.bundleID] = nil }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.white.opacity(0.05)))
                .overlay(Circle().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

/// Acomoda elementos en filas que saltan de línea (para las píldoras de perfiles).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}
