import Foundation
import CLunaDSP

@MainActor func runTests() {
    var failures = 0
    func expect(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FALLA: \(msg)") } else { print("ok: \(msg)") } }

    // 1. El JSON de Swift lo entiende Rust.
    var p = Profile.flat(named: "Prueba")
    p.layers[0].bands[2].gain = 6   // 1 kHz +6 dB
    p.preampDb = -2
    let freqs = [1000.0, 20.0]
    let c = EQMath.profileCurve(p, freqs: freqs)
    expect(abs(c[0] - 4.0) < 0.05, "curva en 1 kHz = +6 − 2 = \(c[0])")
    expect(abs(c[1] + 2.0) < 0.2, "curva en 20 Hz ≈ −2 (preamp) = \(c[1])")

    // 2. Capa Pen + Multiply pasa por el ajuste y la curva real se parece a la ideal.
    var pen = Layer(name: "Dibujo", kind: .pen, points: [[100, 4], [1000, -3], [8000, 2]])
    pen.blend = .add
    p.layers.append(pen)
    let fs = EQMath.logFreqs(60)
    let ideal = EQMath.profileCurve(p, freqs: fs)
    let real = EQMath.profileCurve(p, freqs: fs, realized: true)
    let maxErr = zip(ideal, real).map { abs($0 - $1) }.max() ?? 99
    expect(maxErr < 1.0, "Pen ajustado: error máximo \(maxErr) dB")

    // 3. Convertir Pen a puntos.
    let bands = EQMath.fitLayer(pen, maxFilters: 8)
    expect(!bands.isEmpty && bands.count <= 8, "Pen → \(bands.count) puntos")

    // 4. Motor: procesa audio con el perfil de Swift.
    let e = DSPEngine(sampleRate: 48_000)
    expect(e.setProfile(p), "el motor acepta el perfil de Swift")
    e.setChannels(2)
    var l = [Float](repeating: 0.1, count: 512), r = l
    l.withUnsafeMutableBufferPointer { lb in
        r.withUnsafeMutableBufferPointer { rb in
            var ptrs: [UnsafeMutablePointer<Float>?] = [lb.baseAddress, rb.baseAddress]
            luna_engine_process(e.raw, &ptrs, 2, 512)
        }
    }
    expect(l.allSatisfy { $0.isFinite }, "audio procesado sin NaN")
    expect(e.takePeakDb() > -60, "medidor de pico funciona")

    // 5. AutoEQ.
    let ae = EQMath.parseAutoEq("Preamp: -6.2 dB\nFilter 1: ON LSC Fc 105 Hz Gain 5.6 dB Q 0.70\nFilter 2: ON PK Fc 2000 Hz Gain -2.1 dB Q 1.41\n", name: "HD 600")
    expect(ae.preampDb == -6.2 && ae.layer?.bands.count == 2 && ae.layer?.bands[0].type == .lowShelf, "AutoEQ leído")

    // 6. Perfiles: prioridad app > dispositivo > global y guardado.
    let store = ProfileStore()
    let flat = store.profiles[0].name
    let bass = store.profiles[1].name
    let rock = store.profiles.first { $0.name == "Rock" }!.name
    store.setSettings { $0.globalProfile = flat }
    store.assign(bass, toDevice: "dac-1", name: "DAC")
    store.assign(rock, toApp: "com.spotify.client", name: "Spotify")
    expect(store.resolvedProfile(app: nil, device: "dac-1").name == bass, "perfil del dispositivo")
    expect(store.resolvedProfile(app: nil, device: "otro").name == flat, "global si el dispositivo no tiene")
    expect(store.resolvedProfile(app: "com.spotify.client", device: "dac-1").name == rock, "la app gana al dispositivo")
    store.assign(flat, toApp: "com.spotify.client", name: "Spotify", onlyDevice: "dac-1")
    expect(store.resolvedProfile(app: "com.spotify.client", device: "dac-1").name == flat, "perfil de app solo en ese dispositivo")
    expect(store.appsWithProfiles.contains("com.spotify.client"), "Spotify tiene perfil propio")
    store.setExcluded(true, app: "com.game", name: "Juego")
    expect(store.excludedApps == ["com.game"] && !store.appsWithProfiles.contains("com.game"), "modo juego: excluida")

    // 7. El JSON de un perfil va y vuelve igual.
    let data = p.jsonData()
    let back = try? JSONDecoder().decode(Profile.self, from: data)
    expect(back?.layers.count == 2 && back?.layers[1].points.count == 3 && back?.preampDb == -2, "perfil JSON ida y vuelta")
    // Archivos viejos sin campos nuevos se leen igual.
    let old = try? JSONDecoder().decode(Profile.self, from: Data(#"{"name":"Viejo","layers":[]}"#.utf8))
    expect(old?.limiter == true && old?.centerLayers.isEmpty == true, "perfil viejo compatible")

    print(failures == 0 ? "TODO OK" : "\(failures) FALLAS")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { runTests() }
