import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Ventana principal: una sola barra arriba (junto a los botones de la ventana) con todas las
/// opciones, y debajo solo el ecualizador o la pestaña de dispositivos y apps.
struct MainView: View {
    @Environment(ProfileStore.self) private var store
    @Environment(EditorState.self) private var editor

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                TopBar()
                    .frame(height: TopBar.height)
                Group {
                    if editor.tab == .equalizer {
                        EqualizerPane()
                    } else {
                        RoutingView()
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
                .padding(.top, 6)
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(WindowChrome())
        .environment(\.accent, Color(hexString: store.settings.accentHex))
        .preferredColorScheme(.dark)
        .tint(Color(hexString: store.settings.accentHex))
    }
}

/// Barra de título alta (52 pt) y transparente: los botones rojo/amarillo/verde quedan centrados
/// a la altura de la barra de opciones. Usa una barra de herramientas vacía de AppKit, sin ítems,
/// para que macOS no dibuje nada encima.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
            if w.toolbar == nil {
                let tb = NSToolbar(identifier: "LunaEQ.chrome")
                tb.showsBaselineSeparator = false
                tb.allowsUserCustomization = false
                w.toolbar = tb
            }
            w.toolbarStyle = .unified
            w.titlebarSeparatorStyle = .none
        }
    }
}

/// Dispositivo actual y delay añadido, en corto (el detalle va en la ayuda al pasar el ratón).
struct DeviceChip: View {
    @Environment(AudioController.self) private var audio
    @Environment(ProfileStore.self) private var store
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: audio.device?.symbol ?? "speaker.slash")
                .foregroundStyle(audio.errorMessage == nil ? accent : Theme.overload)
            Text(audio.device?.name ?? L("Sin salida", "No output"))
                .font(Theme.font(13, .medium)).foregroundStyle(Theme.ink)
                .lineLimit(1).truncationMode(.tail)
            Text(short).font(Theme.font(12))
                .foregroundStyle(audio.errorMessage == nil ? Theme.soft : Theme.overload)
                .lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12).frame(height: TopBar.control)
        .background(Capsule().fill(Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
        .frame(maxWidth: 230, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
        .help((audio.device?.name ?? L("Sin salida", "No output")) + " · " + status)
    }

    private var short: String {
        if !store.settings.enabled { return L("Directo", "Direct") }
        if audio.errorMessage != nil { return L("Error", "Error") }
        if audio.running { return String(format: "%.1f ms", audio.latencyMs) }
        return "…"
    }

    private var status: String {
        if !store.settings.enabled { return L("Apagado: sonido directo", "Off: direct sound") }
        if audio.errorMessage != nil { return L("Error: revisa Dispositivos y apps", "Error: see Devices & apps") }
        if audio.running { return String(format: L("≈ %.1f ms de delay", "≈ %.1f ms delay"), audio.latencyMs) }
        return L("Iniciando…", "Starting…")
    }
}

/// Pestañas en íconos: ecualizador y dispositivos/apps.
struct TabIcons: View {
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            item(.equalizer, "slider.vertical.3", L("Ecualizador", "Equalizer"))
            item(.routing, "hifispeaker.2", L("Dispositivos y apps", "Devices & apps"))
        }
        .padding(3)
        .frame(height: TopBar.control)
        .background(Capsule().fill(Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
    }

    private func item(_ tab: MainTab, _ symbol: String, _ title: String) -> some View {
        let on = editor.tab == tab
        return Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(on ? Theme.dark : Theme.soft)
            .frame(width: 40, height: TopBar.control - 6)
            .background {
                if on { Capsule().fill(accent).matchedGeometryEffect(id: "tab", in: ns) }
            }
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { editor.tab = tab }
            }
            .help(title)
    }
}

/// Pestaña del ecualizador.
struct EqualizerPane: View {
    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Card(padding: 18) {
                    HStack(spacing: 14) {
                        PreampBar()
                        VStack(spacing: 12) {
                            EqGraphView()
                                .frame(minHeight: 300)
                                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.03)))
                            OverviewView()
                                .frame(height: 72)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.04)))
                        }
                    }
                }
                Card(padding: 22) { CurveCard() }
                    .frame(width: 390)
            }
            .frame(maxHeight: .infinity)
            LayersStrip()
        }
    }
}

// MARK: - Barra superior

struct TopBar: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent
    @Local private var renaming = false
    @Local private var newName = ""

    private var profile: Profile { store.editing }
    private var layerIdx: Int { profile.clampedLayerIndex(editor.layerIndex, group: editor.group) }
    private var layer: Layer? {
        let ls = profile.layers(for: editor.group)
        return ls.isEmpty ? nil : ls[layerIdx]
    }

    static let height: CGFloat = 52
    static let control: CGFloat = 32

    var body: some View {
        HStack(spacing: 10) {
            // Espacio para los botones rojo/amarillo/verde de la ventana.
            Color.clear.frame(width: 70, height: 1)
            TabIcons()
            profileMenu
            // Solo cuando editas el perfil de una app; el dispositivo ya se ve a la derecha.
            if case .app = editor.target { targetChip }
            Spacer(minLength: 8)
            if editor.tab == .equalizer {
                PillPicker(options: [EditorMode.parametric, .pen], selection: Binding(
                    get: { layer?.kind == .pen ? .pen : .parametric },
                    set: { setMode($0) }), label: { $0 == .parametric ? "Parametric" : "Pen" },
                    height: Self.control)
                    .frame(width: 190)
                    .help(L("Parametric: puntos con tipo, frecuencia, ganancia y Q. Pen: anclas unidas por una curva, como la pluma de Illustrator. Al cambiar, el sonido se conserva.",
                            "Parametric: points with type, frequency, gain and Q. Pen: anchors joined by a curve, like Illustrator's pen tool. Switching keeps the sound."))
                RoundButton(symbol: "minus", size: Self.control, help: L("Quitar el punto elegido (en Pen, el ancla)", "Remove the selected point (in Pen, the anchor)")) { removeBand() }
                RoundButton(symbol: "plus", filled: true, size: Self.control, help: L("Agregar un punto en el hueco más grande", "Add a point in the biggest gap")) { addBand() }
                Divider().frame(height: 20).padding(.horizontal, 2)
            }
            if store.unsaved != nil {
                Button(L("Guardar", "Save")) { store.saveUnsaved() }.buttonStyle(PillButtonStyle())
                Button(L("Descartar", "Discard")) { store.discardUnsaved() }.buttonStyle(PillButtonStyle())
            }
            DeviceChip()
            RoundButton(symbol: "power", filled: store.settings.enabled, size: Self.control + 2,
                        help: L("Encender o apagar Luna EQ. Apagado, el sonido va directo sin delay.",
                                "Turn Luna EQ on or off. When off, sound goes direct with no delay.")) {
                audio.setEnabled(!store.settings.enabled)
            }
        }
        .padding(.leading, 12).padding(.trailing, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Arrastrar la barra mueve la ventana, como una barra de título normal.
            Color.white.opacity(0.0001).gesture(WindowDragGesture())
        }
        .alert(L("Renombrar perfil", "Rename profile"), isPresented: $renaming) {
            TextField(L("Nombre", "Name"), text: $newName)
            Button(L("Renombrar", "Rename")) { store.rename(profile.name, to: newName) }
            Button(L("Cancelar", "Cancel"), role: .cancel) {}
        }
    }

    private var profileMenu: some View {
        Menu {
            ForEach(store.profiles) { p in
                Button { choose(p.name) } label: {
                    if p.name == profile.name { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Divider()
            Button(L("Nuevo perfil", "New profile")) { choose(store.newProfile()) }
            Button(L("Duplicar", "Duplicate")) { if let n = store.duplicate(profile.name) { choose(n) } }
            Button(L("Renombrar…", "Rename…")) { newName = profile.name; renaming = true }
            Button(L("Eliminar", "Delete"), role: .destructive) { store.delete(profile.name) }
                .disabled(store.profiles.count <= 1)
            Divider()
            Button(L("Importar AutoEQ (ParametricEQ.txt)…", "Import AutoEQ (ParametricEQ.txt)…")) { Importers.autoEq(store: store, editor: editor) }
            Button(L("Importar perfil…", "Import profile…")) { Importers.profile(store: store) { choose($0) } }
            Button(L("Exportar perfil…", "Export profile…")) { Importers.export(store: store, name: profile.name) }
            Divider()
            Toggle(L("Auto-save (guardar cada cambio)", "Auto-save (save every change)"), isOn: Binding(
                get: { store.settings.autoSave },
                set: { v in store.setSettings { $0.autoSave = v } }))
        } label: {
            HStack(spacing: 8) {
                Text(profile.name.uppercased()).foregroundStyle(accent).fontWeight(.semibold).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.soft)
            }
            .font(Theme.font(14))
            .padding(.horizontal, 14).frame(height: TopBar.control)
            .frame(maxWidth: 220)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Perfil que estás editando. Aquí también: nuevo, duplicar, importar, exportar y auto-save.",
                "Profile you're editing. Also here: new, duplicate, import, export and auto-save."))
    }

    /// Para quién es el perfil elegido arriba: el dispositivo actual o una app.
    private var targetChip: some View {
        HStack(spacing: 6) {
            switch editor.target {
            case .device:
                Image(systemName: audio.device?.symbol ?? "hifispeaker")
                Text(audio.device?.name ?? "—").lineLimit(1)
            case let .app(_, name):
                Image(systemName: "app")
                Text(name).lineLimit(1)
                Button { editor.target = .device } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
            }
        }
        .font(Theme.font(13))
        .foregroundStyle(Theme.soft)
        .padding(.horizontal, 12).frame(height: TopBar.control - 4)
        .background(Capsule().fill(Color.white.opacity(0.04)))
        .help(L("El perfil que elijas se usa aquí.", "The profile you pick is used here."))
        .frame(maxWidth: 170)
    }

    private func choose(_ name: String) {
        store.select(name)
        editor.layerIndex = 0
        editor.selectedBand = 0
        switch editor.target {
        case .device:
            if let d = audio.device { store.assign(name, toDevice: d.uid, name: d.name) }
        case let .app(bundle, appName):
            store.assign(name, toApp: bundle, name: appName)
        }
    }

    private func setMode(_ mode: EditorMode) {
        guard let layer, layer.kind != (mode == .pen ? .pen : .parametric) else { return }
        let idx = layerIdx
        let origin = editor.penOrigin[layer.id]
        store.edit { p in
            var ls = p.layers(for: editor.group)
            if mode == .pen {
                // Anclas que siguen la curva actual: suena igual, pero ahora se edita con la pluma.
                ls[idx].anchors = PenMath.anchors(following: { EQMath.layerCurve(layer, freqs: $0) })
                ls[idx].kind = .pen
                ls[idx].syncPen()
            } else {
                if let origin, origin.anchors == layer.anchors {
                    // No se tocó nada en Pen: vuelven los puntos originales, exactos.
                    ls[idx].bands = origin.bands
                } else {
                    // Se editó en Pen: se aproxima con pocos filtros (las correcciones inaudibles se descartan).
                    ls[idx].bands = EQMath.fitLayer(layer, maxFilters: 8)
                }
                ls[idx].kind = .parametric
            }
            p.setLayers(ls, for: editor.group)
        }
        if mode == .pen {
            let now = store.editing.layers(for: editor.group)
            if now.indices.contains(idx) { editor.penOrigin[layer.id] = (now[idx].anchors, layer.bands) }
        } else {
            editor.penOrigin[layer.id] = nil
        }
        editor.selectedBand = 0
    }

    /// Agrega un punto en el hueco más grande de la curva (como Luna Player).
    private func addBand() {
        guard let layer else { return }
        let freqs = layer.kind == .pen ? layer.anchors.map(\.freq) : layer.bands.map(\.freq)
        guard freqs.count < (layer.kind == .pen ? 32 : EditorState.maxBands) else { return }
        let sorted = (freqs + [EQMath.minHz, EQMath.maxHz]).sorted()
        var best = 1000.0, gap = -1.0
        for i in 0..<(sorted.count - 1) {
            let g = log(sorted[i + 1] / sorted[i])
            if g > gap { gap = g; best = (sorted[i] * sorted[i + 1]).squareRoot() }
        }
        let f = best < 1000 ? best.rounded() : (best / 10).rounded() * 10
        let idx = layerIdx
        var selected = 0
        store.edit { p in
            var ls = p.layers(for: editor.group)
            if layer.kind == .pen {
                // El ancla nueva cae sobre la curva actual: no cambia el sonido hasta que la muevas.
                let new = PenAnchor(freq: f, gain: (PenMath.value(PenMath.sorted(ls[idx].anchors), at: f) * 10).rounded() / 10)
                ls[idx].anchors.append(new)
                ls[idx].syncPen()
                if let i = ls[idx].anchors.firstIndex(where: { $0.id == new.id }) {
                    ls[idx].anchors[i].slope = PenMath.autoSlope(ls[idx].anchors, i)
                    selected = i
                }
                ls[idx].syncPen()
            } else {
                ls[idx].bands.append(Band(freq: f))
                selected = ls[idx].bands.count - 1
            }
            p.setLayers(ls, for: editor.group)
        }
        editor.selectedBand = selected
    }

    private func removeBand() {
        guard let layer else { return }
        let i = editor.selectedBand, idx = layerIdx
        if layer.kind == .pen {
            guard layer.anchors.indices.contains(i) else { return }
        } else {
            guard layer.bands.indices.contains(i) else { return }
        }
        store.edit { p in
            var ls = p.layers(for: editor.group)
            if layer.kind == .pen {
                ls[idx].anchors.remove(at: i)
                ls[idx].syncPen()
            } else {
                ls[idx].bands.remove(at: i)
            }
            p.setLayers(ls, for: editor.group)
        }
        editor.selectedBand = max(0, i - 1)
    }
}

// MARK: - Capas

struct LayersStrip: View {
    @Environment(ProfileStore.self) private var store
    @Environment(AudioController.self) private var audio
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent
    @Local private var renamingIndex: Int?
    @Local private var newName = ""

    var body: some View {
        @Bindable var editor = editor
        let layers = store.editing.layers(for: editor.group)
        let current = store.editing.clampedLayerIndex(editor.layerIndex, group: editor.group)
        HStack(spacing: 12) {
            Text(L("Capas", "Layers")).font(Theme.font(18, .semibold)).foregroundStyle(Theme.ink)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(layers.enumerated()), id: \.element.id) { i, l in
                        chip(l, index: i, selected: i == current)
                    }
                }
            }
            Menu {
                Button(L("Capa con puntos", "Point layer")) { add(.parametric) }
                Button(L("Capa con pluma (Pen)", "Pen layer")) { add(.pen) }
                Button(L("Importar AutoEQ…", "Import AutoEQ…")) { Importers.autoEq(store: store, editor: editor) }
            } label: {
                Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                    .frame(width: 36, height: 36).background(Circle().fill(Color.white.opacity(0.06)))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Spacer()
            if (audio.device?.channels ?? 2) > 2 || editor.group != .all {
                Text(L("Canales", "Channels")).font(Theme.font(14)).foregroundStyle(Theme.soft)
                PillPicker(options: ChannelGroup.allCases, selection: Binding(
                    get: { editor.group },
                    set: { editor.group = $0; editor.layerIndex = 0; editor.selectedBand = 0 })) { $0.label }
                    .frame(width: 300)
                InfoDot(text: L("Con audio 5.1 / 7.1, Centro y Traseros suman sus propias capas encima de las de Todos.",
                                "With 5.1 / 7.1 audio, Center and Surround add their own layers on top of All."))
            }
        }
        .alert(L("Renombrar capa", "Rename layer"), isPresented: Binding(get: { renamingIndex != nil }, set: { if !$0 { renamingIndex = nil } })) {
            TextField(L("Nombre", "Name"), text: $newName)
            Button(L("Renombrar", "Rename")) {
                if let i = renamingIndex { update { $0[i].name = newName } }
            }
            Button(L("Cancelar", "Cancel"), role: .cancel) {}
        }
    }

    private func chip(_ l: Layer, index i: Int, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: l.kind == .pen ? "pencil.tip" : "slider.horizontal.3")
            Text(l.name.isEmpty ? L("Capa \(i + 1)", "Layer \(i + 1)") : l.name).lineLimit(1)
            if i > 0 { Text(l.blend.label).foregroundStyle(Theme.faint) }
            Button { update { $0[i].enabled.toggle() } } label: {
                Image(systemName: l.enabled ? "eye" : "eye.slash")
            }.buttonStyle(.plain)
        }
        .font(Theme.font(14, selected ? .semibold : .regular))
        .foregroundStyle(selected ? Theme.ink : Theme.soft)
        .opacity(l.enabled ? 1 : 0.55)
        .padding(.horizontal, 14).frame(height: 38)
        .background(Capsule().fill(selected ? accent.opacity(0.22) : Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(selected ? accent : Theme.cardStroke, lineWidth: selected ? 1.5 : 1))
        .onTapGesture {
            editor.layerIndex = i
            editor.selectedBand = 0
        }
        .contextMenu {
            Button(L("Renombrar…", "Rename…")) { newName = l.name; renamingIndex = i }
            Button(L("Duplicar", "Duplicate")) {
                update { ls in
                    var copy = Layer(name: l.name + " 2", kind: l.kind, bands: l.bands, anchors: l.anchors)
                    copy.blend = l.blend
                    copy.opacity = l.opacity
                    ls.insert(copy, at: i + 1)
                }
            }
            Button(L("Eliminar", "Delete"), role: .destructive) {
                update { $0.remove(at: i) }
                editor.layerIndex = max(0, i - 1)
            }
        }
    }

    private func update(_ change: (inout [Layer]) -> Void) {
        store.edit { p in
            var ls = p.layers(for: editor.group)
            change(&ls)
            p.setLayers(ls, for: editor.group)
        }
    }

    private func add(_ kind: LayerKind) {
        update { ls in
            ls.append(Layer(name: L("Capa", "Layer") + " \(ls.count + 1)", kind: kind,
                            bands: kind == .parametric ? [Band(freq: 1000)] : [],
                            anchors: kind == .pen ? Profile.defaultFreqs.map { PenAnchor(freq: $0, gain: 0) } : []))
        }
        editor.layerIndex = store.editing.layers(for: editor.group).count - 1
        editor.selectedBand = 0
    }
}

// MARK: - Importar y exportar

@MainActor
enum Importers {
    static func autoEq(store: ProfileStore, editor: EditorState) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.title = L("Elige un ParametricEQ.txt de AutoEq", "Choose an AutoEq ParametricEQ.txt")
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "")
        let r = EQMath.parseAutoEq(text, name: name)
        guard var layer = r.layer else {
            let alert = NSAlert()
            alert.messageText = L("No se pudo leer el archivo", "Couldn't read the file")
            alert.informativeText = r.error ?? ""
            alert.runModal()
            return
        }
        layer.name = "AutoEQ · \(name)"
        store.edit { p in
            p.layers.insert(layer, at: 0)
            // El preamp de AutoEQ evita que la corrección sature.
            p.preampDb = min(p.preampDb, r.preampDb ?? 0)
        }
        editor.group = .all
        editor.layerIndex = 0
        editor.selectedBand = 0
    }

    static func profile(store: ProfileStore, then: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
              let name = store.importProfile(data) else { return }
        then(name)
    }

    static func export(store: ProfileStore, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(name).json"
        guard panel.runModal() == .OK, let url = panel.url, let data = store.exportData(name) else { return }
        try? data.write(to: url)
    }
}
