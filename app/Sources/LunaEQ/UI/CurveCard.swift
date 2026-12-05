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

            Menu {
                ForEach(FilterType.allCases) { t in
                    Button(t.label) {
                        let i = editor.selectedBand
                        updateLayer { l in
                            l.bands[i].type = t
                            l.bands[i].q = t.defaultQ
                        }
                    }
                }
            } label: {
                HStack {
                    Text(L("Tipo", "Type")).foregroundStyle(Theme.soft)
                    Text(b.type.label).foregroundStyle(accent).fontWeight(.semibold)
                    Spacer()
                    FilterShape(type: b.type).stroke(Theme.ink, lineWidth: 2).frame(width: 56, height: 20)
                    Image(systemName: "chevron.down").foregroundStyle(Theme.ink)
                }
                .font(Theme.font(17))
                .padding(.horizontal, 18)
                .frame(height: 52)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)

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

    @ViewBuilder private func penSection(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Dibujo", "Drawing")).font(Theme.font(26, .semibold)).foregroundStyle(Theme.ink)
            Text(L("\(layer.points.count) puntos · dibuja sobre la gráfica", "\(layer.points.count) points · draw on the graph"))
                .font(Theme.font(15)).foregroundStyle(Theme.soft)
        }
        Text(L("La curva dibujada se convierte en filtros IIR al sonar: no añade delay. La línea punteada rosa muestra lo que suena de verdad.",
               "The drawn curve becomes IIR filters when playing: no added delay. The dotted pink line shows what actually plays."))
            .font(Theme.font(13)).foregroundStyle(Theme.faint)
        HStack(spacing: 10) {
            Button(L("Suavizar", "Smooth")) { updateLayer { $0.points = smooth($0.points) } }
            Button(L("Borrar", "Clear")) { updateLayer { $0.points = [] } }
            Button(L("Convertir a puntos", "Convert to points")) {
                updateLayer { l in
                    l.bands = EQMath.fitLayer(l, maxFilters: 12)
                    l.kind = .parametric
                    l.points = []
                }
                editor.selectedBand = 0
            }
        }
        .buttonStyle(PillButtonStyle())
    }

    private func smooth(_ pts: [[Double]]) -> [[Double]] {
        guard pts.count > 2 else { return pts }
        var out = pts
        for i in 1..<(pts.count - 1) {
            out[i][1] = (pts[i - 1][1] + 2 * pts[i][1] + pts[i + 1][1]) / 4
        }
        return out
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
                          bands: kind == .parametric ? [Band(freq: 1000)] : [])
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
