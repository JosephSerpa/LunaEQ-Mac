import SwiftUI

/// Tarjeta de la derecha: el punto elegido (tipo, frecuencia, ganancia, Q) y la capa
/// (mezcla, posición, opacidad). En modo Pen muestra las herramientas de dibujo.
struct CurveCard: View {
    @Environment(ProfileStore.self) private var store
    @Environment(EditorState.self) private var editor
    @Environment(\.accent) private var accent

    private var profile: Profile { store.editing }
    private var layers: [Layer] { profile.layers(for: editor.group) }
    private var layerIdx: Int { profile.clampedLayerIndex(editor.layerIndex, group: editor.group) }
    private var layer: Layer? { layers.isEmpty ? nil : layers[layerIdx] }

    private func updateLayer(_ change: (inout Layer) -> Void) {
        store.edit { p in
            var ls = p.layers(for: editor.group)
            guard ls.indices.contains(layerIdx) else { return }
            change(&ls[layerIdx])
            p.setLayers(ls, for: editor.group)
        }
    }

    private func band(_ keyPath: WritableKeyPath<Band, Double>) -> Binding<Double> {
        Binding(
            get: {
                guard let l = layer, l.bands.indices.contains(editor.selectedBand) else { return 0 }
                return l.bands[editor.selectedBand][keyPath: keyPath]
            },
            set: { v in
                let i = editor.selectedBand
                updateLayer { l in if l.bands.indices.contains(i) { l.bands[i][keyPath: keyPath] = v } }
            })
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                if let layer {
                    if layer.kind == .pen { penSection(layer) } else { bandSection(layer) }
                    Divider().overlay(Theme.cardStroke)
                    layerSection(layer)
                } else {
                    Text(L("No hay capas en este grupo de canales.", "No layers in this channel group."))
                        .font(Theme.font(14)).foregroundStyle(Theme.soft)
                    Button(L("Agregar capa", "Add layer")) { addLayer(.parametric) }
                }
                Divider().overlay(Theme.cardStroke)
                outputSection
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Punto

    @ViewBuilder private func bandSection(_ layer: Layer) -> some View {
        if layer.bands.indices.contains(editor.selectedBand) {
            let b = layer.bands[editor.selectedBand]
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Curva", "Curve") + " \(editor.selectedBand + 1)").font(Theme.font(26, .semibold)).foregroundStyle(Theme.ink)
                    Text(b.type.usesGain ? "\(formatHz(b.freq)) · \(formatDb(b.gain))" : formatHz(b.freq))
                        .font(Theme.font(16)).foregroundStyle(Theme.soft)
                }
                Spacer()
                Button(L("Reset", "Reset")) {
                    let i = editor.selectedBand
                    updateLayer { l in
                        let f = i < Profile.defaultFreqs.count ? Profile.defaultFreqs[i] : l.bands[i].freq
                        l.bands[i] = Band(freq: f)
                    }
                }
                .buttonStyle(PillButtonStyle())
            }

            TypePicker(selection: b.type) { t in
                let i = editor.selectedBand
                updateLayer { l in
                    l.bands[i].type = t
                    l.bands[i].q = t.defaultQ
                }
            }

            labeled(L("Frecuencia", "Frequency"), formatHz(b.freq),
                    info: L("Dónde actúa el punto, de 20 Hz (graves) a 20 kHz (agudos).", "Where the point acts, from 20 Hz (bass) to 20 kHz (treble).")) {
                LunaSlider(value: band(\.freq), range: 20...20000, logarithmic: true)
            }
            labeled(L("Ganancia", "Gain"), b.type.usesGain ? formatDb(b.gain) : "—",
                    info: L("Cuánto sube o baja. Doble clic en la barra para volver a 0.", "How much it boosts or cuts. Double-click the bar to reset.")) {
                LunaSlider(value: band(\.gain), range: -20...20, centered: true, step: 0.5, disabled: !b.type.usesGain)
            }
            labeled(L("Ancho / resonancia (Q)", "Width / resonance (Q)"), String(format: "Q %.2f", b.q),
                    info: L("Q bajo = curva ancha y suave. Q alto = curva angosta. También con la rueda sobre la gráfica.",
                            "Low Q = wide, gentle curve. High Q = narrow. Also with the scroll wheel over the graph.")) {
                LunaSlider(value: band(\.q), range: 0.3...8, logarithmic: true)
            }
            HStack {
                Toggle(L("Activo", "On"), isOn: Binding(
                    get: { b.enabled },
                    set: { v in let i = editor.selectedBand; updateLayer { $0.bands[i].enabled = v } }))
                    .toggleStyle(.switch).tint(accent)
                Spacer()
                Button(role: .destructive) {
                    let i = editor.selectedBand
                    updateLayer { $0.bands.remove(at: i) }
                    editor.selectedBand = max(0, i - 1)
                } label: { Label(L("Quitar punto", "Remove point"), systemImage: "trash") }
                    .buttonStyle(PillButtonStyle())
            }
            .font(Theme.font(14))
            .foregroundStyle(Theme.soft)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Sin puntos", "No points")).font(Theme.font(24, .semibold)).foregroundStyle(Theme.ink)
                Text(L("Usa + o haz doble clic en la gráfica para agregar uno.", "Use + or double-click the graph to add one."))
                    .font(Theme.font(14)).foregroundStyle(Theme.soft)
            }
        }
    }

    // MARK: - Pen

    private func anchor(_ keyPath: WritableKeyPath<PenAnchor, Double>) -> Binding<Double> {
        Binding(
            get: {
                guard let l = layer, l.anchors.indices.contains(editor.selectedBand) else { return 0 }
                return l.anchors[editor.selectedBand][keyPath: keyPath]
            },
            set: { v in
                guard let l = layer, l.anchors.indices.contains(editor.selectedBand) else { return }
                let id = l.anchors[editor.selectedBand].id
                updateAnchors(keep: id) { a in
                    guard let i = a.firstIndex(where: { $0.id == id }) else { return }
                    a[i][keyPath: keyPath] = v
                    if keyPath == \PenAnchor.slope { a[i].corner = false }
                }
            })
    }

    private func updateAnchors(keep id: UUID? = nil, _ change: (inout [PenAnchor]) -> Void) {
        var newIndex: Int?
        updateLayer { l in
            change(&l.anchors)
            l.syncPen()
            if let id { newIndex = l.anchors.firstIndex { $0.id == id } }
        }
        if let newIndex { editor.selectedBand = newIndex }
    }

    @ViewBuilder private func penSection(_ layer: Layer) -> some View {
        if layer.anchors.indices.contains(editor.selectedBand) {
            let a = layer.anchors[editor.selectedBand]
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Punto", "Point") + " \(editor.selectedBand + 1)").font(Theme.font(26, .semibold)).foregroundStyle(Theme.ink)
                    Text("\(formatHz(a.freq)) · \(formatDb(a.gain))").font(Theme.font(16)).foregroundStyle(Theme.soft)
                }
                Spacer()
                Button(L("Quitar", "Remove")) {
                    let i = editor.selectedBand
                    updateAnchors { $0.remove(at: i) }
                    editor.selectedBand = max(0, i - 1)
                }
                .buttonStyle(PillButtonStyle())
            }
            HStack(spacing: 10) {
                Text(L("Tipo de punto", "Point type")).font(Theme.font(18, .semibold)).foregroundStyle(Theme.ink)
                InfoDot(text: L("Suave: la curva pasa redondeada y sus manejadores fijan la inclinación. Esquina: tramos rectos, sin manejadores. Atajo: Opción+clic en el punto.",
                                "Smooth: the curve passes rounded and its handles set the slope. Corner: straight segments, no handles. Shortcut: Option-click the point."))
                Spacer()
            }
            HStack(spacing: 10) {
                pointTypeChip(L("Suave", "Smooth"), corner: false, current: a.corner)
                pointTypeChip(L("Esquina", "Corner"), corner: true, current: a.corner)
            }
            labeled(L("Frecuencia", "Frequency"), formatHz(a.freq), info: L("Mueve el punto a la izquierda (graves) o derecha (agudos).", "Moves the point left (bass) or right (treble).")) {
                LunaSlider(value: anchor(\.freq), range: 20...20000, logarithmic: true)
            }
            labeled(L("Ganancia", "Gain"), formatDb(a.gain), info: L("Altura del punto. Doble clic en la barra para volver a 0.", "Height of the point. Double-click the bar to reset.")) {
                LunaSlider(value: anchor(\.gain), range: -20...20, centered: true, step: 0.5)
            }
            labeled(L("Inclinación", "Slope"), a.corner ? "—" : String(format: "%+.1f dB/oct", a.slope),
                    info: L("Hacia dónde apunta la curva al pasar por el punto. También arrastrando los manejadores o con la rueda.",
                            "Which way the curve points as it passes. Also by dragging the handles or with the scroll wheel.")) {
                LunaSlider(value: anchor(\.slope), range: -PenMath.maxSlope...PenMath.maxSlope, centered: true, step: 0.1, disabled: a.corner)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Sin puntos", "No points")).font(Theme.font(24, .semibold)).foregroundStyle(Theme.ink)
                Text(L("Haz clic en la gráfica para poner un punto, como con la pluma de Illustrator.",
                       "Click the graph to place a point, like Illustrator's pen tool."))
                    .font(Theme.font(14)).foregroundStyle(Theme.soft)
            }
        }
        Text(L("Clic en un hueco: nuevo punto · arrastra los manejadores: inclinación · Opción+clic: suave/esquina. Suena sin delay añadido (se convierte en filtros IIR).",
               "Click empty space: new point · drag handles: slope · Option-click: smooth/corner. No added delay (it becomes IIR filters)."))
            .font(Theme.font(12)).foregroundStyle(Theme.faint)
        HStack(spacing: 10) {
            Button(L("Suavizar todo", "Smooth all")) { updateAnchors { $0 = PenMath.smoothAll($0) } }
            Button(L("Convertir a Parametric", "Convert to Parametric")) {
                updateLayer { l in
                    l.bands = EQMath.fitLayer(l, maxFilters: 12)
                    l.kind = .parametric
                }
                editor.selectedBand = 0
            }
        }
        .buttonStyle(PillButtonStyle())
    }

    private func pointTypeChip(_ title: String, corner: Bool, current: Bool) -> some View {
        let on = corner == current
        return HStack(spacing: 8) {
            PointTypeShape(corner: corner).stroke(on ? Theme.dark : Theme.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 34, height: 16)
            Text(title).font(Theme.font(14, on ? .semibold : .regular))
        }
        .foregroundStyle(on ? Theme.dark : Theme.soft)
        .padding(.horizontal, 16).frame(height: 38)
        .background(Capsule().fill(on ? accent : Color.white.opacity(0.04)))
        .overlay(Capsule().stroke(on ? .clear : Theme.cardStroke, lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture {
            guard let l = layer, l.anchors.indices.contains(editor.selectedBand) else { return }
            let id = l.anchors[editor.selectedBand].id
            updateAnchors(keep: id) { a in
                guard let i = a.firstIndex(where: { $0.id == id }) else { return }
                a[i].corner = corner
                if !corner { a[i].slope = PenMath.autoSlope(a, i) }
            }
        }
    }

    // MARK: - Capa

    @ViewBuilder private func layerSection(_ layer: Layer) -> some View {
        HStack {
            Text(L("Mezcla", "Blend")).font(Theme.font(20, .semibold)).foregroundStyle(Theme.ink)
            InfoDot(text: L("Cómo se combina esta capa con las de abajo. Sumar y Restar son exactas; Multiplicar y Encima se ajustan con filtros.",
                            "How this layer combines with the ones below. Add and Subtract are exact; Multiply and Over are fitted with filters."))
            Spacer()
            Text(L("Capa \(layerIdx + 1) de \(layers.count)", "Layer \(layerIdx + 1) of \(layers.count)"))
                .font(Theme.font(16)).foregroundStyle(Theme.soft)
            RoundButton(symbol: "chevron.up", size: 36, help: L("Subir capa", "Move layer up")) { move(-1) }
            RoundButton(symbol: "chevron.down", size: 36, help: L("Bajar capa", "Move layer down")) { move(1) }
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Blend.allCases) { bl in
                    let on = layer.blend == bl
                    Text(bl.label)
                        .font(Theme.font(14, on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.dark : Theme.soft)
                        .padding(.horizontal, 16).frame(height: 36)
                        .background(Capsule().fill(on ? accent : Color.white.opacity(0.04)))
                        .overlay(Capsule().stroke(on ? .clear : Theme.cardStroke, lineWidth: 1))
                        .onTapGesture { if layerIdx > 0 { updateLayer { $0.blend = bl } } }
                }
            }
        }
        .disabled(layerIdx == 0)
        .opacity(layerIdx == 0 ? 0.5 : 1)
        labeled(L("Opacidad", "Opacity"), "\(Int((layer.opacity * 100).rounded())) %",
                info: L("Cuánto se nota esta capa.", "How strongly this layer applies.")) {
            LunaSlider(value: Binding(get: { layer.opacity }, set: { v in updateLayer { $0.opacity = v } }), range: 0...1)
        }
    }

    private func move(_ dir: Int) {
        let to = layerIdx + dir
        guard layers.indices.contains(to) else { return }
        let from = layerIdx
        store.edit { p in
            var ls = p.layers(for: editor.group)
            ls.swapAt(from, to)
            p.setLayers(ls, for: editor.group)
        }
        editor.layerIndex = to
    }

    private func addLayer(_ kind: LayerKind) {
        store.edit { p in
            var ls = p.layers(for: editor.group)
            var l = Layer(name: L("Capa", "Layer") + " \(ls.count + 1)", kind: kind,
                          bands: kind == .parametric ? [Band(freq: 1000)] : [],
                          anchors: kind == .pen ? Profile.defaultFreqs.map { PenAnchor(freq: $0, gain: 0) } : [])
            if editor.group != .all && ls.isEmpty { l.name = editor.group.label }
            ls.append(l)
            p.setLayers(ls, for: editor.group)
        }
        editor.layerIndex = store.editing.layers(for: editor.group).count - 1
    }

    // MARK: - Salida

    @ViewBuilder private var outputSection: some View {
        Text(L("Salida", "Output")).font(Theme.font(20, .semibold)).foregroundStyle(Theme.ink)
        labeled(L("Volumen extra", "Extra volume"), formatDb(profile.boostDb),
                info: L("Sube el volumen después del EQ. Puede saturar: el limitador lo controla.",
                        "Raises the volume after the EQ. May clip: the limiter keeps it in check.")) {
            LunaSlider(value: Binding(get: { profile.boostDb }, set: { v in store.edit { $0.boostDb = v } }),
                       range: 0...20, step: 0.5)
        }
        Toggle(L("Limitador suave", "Soft limiter"), isOn: Binding(get: { profile.limiter }, set: { v in store.edit { $0.limiter = v } }))
            .toggleStyle(.switch).tint(accent)
            .font(Theme.font(15)).foregroundStyle(Theme.soft)
    }

    private func labeled<C: View>(_ title: String, _ value: String, info: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(Theme.font(18, .semibold)).foregroundStyle(Theme.ink)
                InfoDot(text: info)
                Spacer()
                Text(value).font(Theme.font(18, .medium)).foregroundStyle(accent).monospacedDigit()
            }
            content()
        }
    }
}

/// Botón en píldora, discreto.
struct PillButtonStyle: ButtonStyle {
    @Environment(\.accent) private var accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(15, .medium))
            .foregroundStyle(accent)
            .padding(.horizontal, 16).frame(height: 36)
            .background(Capsule().fill(accent.opacity(configuration.isPressed ? 0.28 : 0.16)))
    }
}

/// Selector de tipo de filtro: lista oscura con el dibujo de cada curva, como en Luna Player.
struct TypePicker: View {
    let selection: FilterType
    let onPick: (FilterType) -> Void
    @Environment(\.accent) private var accent
    @Local private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack {
                Text(L("Tipo", "Type")).foregroundStyle(Theme.soft)
                Text(selection.label).foregroundStyle(accent).fontWeight(.semibold)
                Spacer()
                FilterIcon(type: selection, color: Theme.ink).frame(width: 64, height: 22)
                Image(systemName: "chevron.down").foregroundStyle(Theme.ink)
            }
            .font(Theme.font(17))
            .padding(.horizontal, 18)
            .frame(height: 52)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(FilterType.allCases) { t in
                    let on = t == selection
                    Button {
                        onPick(t)
                        open = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark").opacity(on ? 1 : 0).foregroundStyle(accent)
                            Text(t.label)
                                .font(Theme.font(19, on ? .semibold : .regular))
                                .foregroundStyle(on ? accent : Theme.ink)
                            Spacer(minLength: 24)
                            FilterIcon(type: t, color: accent).frame(width: 72, height: 26)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 10)
            .frame(width: 330)
            .background(Color.black)
            .preferredColorScheme(.dark)
        }
    }
}

/// Dibujo de un tipo de filtro con su línea de 0 dB de fondo.
struct FilterIcon: View {
    let type: FilterType
    let color: Color

    var body: some View {
        ZStack {
            GeometryReader { g in
                Path { p in
                    p.move(to: CGPoint(x: 0, y: g.size.height / 2))
                    p.addLine(to: CGPoint(x: g.size.width, y: g.size.height / 2))
                }
                .stroke(Theme.ink.opacity(0.22), lineWidth: 1)
            }
            FilterShape(type: type).stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Dibujo del tipo de punto del modo Pen: curva suave o esquina.
struct PointTypeShape: Shape {
    let corner: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        if corner {
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        } else {
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.9))
        }
        return p
    }
}
