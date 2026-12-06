import AudioToolbox
import CLunaDSP
import CoreAudio
import Foundation

/// Una fuente de audio capturada: el resto del sistema o una app con perfil propio.
struct TapSource {
    enum Kind {
        /// Todo menos estos procesos. `multichannel` usa los canales reales del dispositivo (5.1 / 7.1).
        case global(excluding: [AudioObjectID], multichannel: Bool)
        /// Solo estos procesos (una app y sus procesos auxiliares), mezclados en estéreo.
        case app(processes: [AudioObjectID])
    }
    let key: String
    let kind: Kind
    let engine: DSPEngine
}

/// Taps de Core Audio + dispositivo agregado privado + IOProc que llama al motor Rust.
///
/// Cadena: taps (mute-when-tapped) → aggregate device (un solo reloj con la salida)
/// → IOProc: cada tap se procesa con su motor y se suma a la salida.
final class TapGraph {
    private(set) var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var tapIDs: [AudioObjectID] = []
    private var procID: AudioDeviceIOProcID?
    private let render: RenderContext
    let output: OutputDevice
    private(set) var bufferFrames: UInt32 = 0

    init(output: OutputDevice, sources: [TapSource], bufferFrames requested: UInt32) throws {
        self.output = output
        var lanes: [RenderContext.LaneSpec] = []
        var tapUIDs: [String] = []
        var tapIDs: [AudioObjectID] = []
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        do {
            for s in sources {
                let desc: CATapDescription
                var channels = 2
                switch s.kind {
                case let .global(excluding, multichannel):
                    // En macOS 27 la API recibe los AudioObjectID directamente.
                    let ex = excluding
                    if multichannel && output.channels > 2 {
                        desc = CATapDescription(__excludingProcesses: ex.map { NSNumber(value: $0) }, andDeviceUID: output.uid, withStream: 0)
                        channels = output.channels
                    } else {
                        desc = CATapDescription(stereoGlobalTapButExcludeProcesses: ex)
                    }
                case let .app(processes):
                    desc = CATapDescription(stereoMixdownOfProcesses: processes)
                }
                desc.uuid = UUID()
                desc.name = "Luna EQ – \(s.key)"
                desc.isPrivate = true
                desc.muteBehavior = .mutedWhenTapped
                var tapID = AudioObjectID(kAudioObjectUnknown)
                try check(AudioHardwareCreateProcessTap(desc, &tapID), "No se pudo crear el tap de \(s.key)")
                tapIDs.append(tapID)
                tapUIDs.append(desc.uuid.uuidString)

                // Formato real del tap (canales).
                var fmt = AudioStreamBasicDescription()
                var addr = CA.address(kAudioTapPropertyFormat)
                var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                if AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &fmt) == noErr, fmt.mChannelsPerFrame > 0 {
                    channels = Int(fmt.mChannelsPerFrame)
                }
                lunaLog("tap \(s.key): id \(tapID), \(channels) canales, \(fmt.mSampleRate) Hz, flags \(fmt.mFormatFlags)")
                s.engine.setSampleRate(output.sampleRate)
                s.engine.setChannels(channels)
                lanes.append(.init(engine: s.engine.raw, channels: channels, isApp: { if case .app = s.kind { return true }; return false }()))
            }

            let aggUID = "com.josephserpa.lunaeq.aggregate.\(UUID().uuidString)"
            let dict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Luna EQ",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceMainSubDeviceKey: output.uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
                kAudioAggregateDeviceTapListKey: tapUIDs.map {
                    [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: $0] as [String: Any]
                },
            ]
            try check(AudioHardwareCreateAggregateDevice(dict as CFDictionary, &aggregateID),
                      "No se pudo crear el dispositivo agregado")

            // Búfer pequeño = poco delay.
            CA.set(aggregateID, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, requested)
            let actual: UInt32 = CA.get(aggregateID, kAudioDevicePropertyBufferFrameSize, default: requested)

            lunaLog("agregado \(aggregateID) sobre \(output.name) (\(output.uid)), búfer pedido \(requested), real \(actual)")
            self.bufferFrames = actual
            self.tapIDs = tapIDs
            self.aggregateID = aggregateID
            // El sistema puede pedir más cuadros que el búfer configurado: se reserva de sobra.
            render = RenderContext(lanes: lanes, maxFrames: Int(max(actual, 4096)) * 2,
                                   outputChannels: output.channels)
        } catch {
            Self.destroy(aggregate: aggregateID, taps: tapIDs)
            throw error
        }
    }

    func start() throws {
        let ctx = render
        var proc: AudioDeviceIOProcID?
        // Cola nil: el bloque corre directo en el hilo de audio de tiempo real.
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, nil) { _, input, _, output, _ in
            ctx.process(input: input, output: output)
        }, "No se pudo crear el IOProc")
        procID = proc
        try check(AudioDeviceStart(aggregateID, proc), "No se pudo iniciar el audio")
    }

    func stop() {
        if let p = procID {
            AudioDeviceStop(aggregateID, p)
            AudioDeviceDestroyIOProcID(aggregateID, p)
            procID = nil
        }
        Self.destroy(aggregate: aggregateID, taps: tapIDs)
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapIDs = []
    }

    deinit { stop() }

    private static func destroy(aggregate: AudioObjectID, taps: [AudioObjectID]) {
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        for t in taps.reversed() { AudioHardwareDestroyProcessTap(t) }
    }

    var diagnostics: String { render.diagnostics }

    /// Delay que añade Luna EQ, estimado: búfer + latencia de entrada del tap + margen de seguridad.
    var addedLatencyMs: Double {
        let sr = output.sampleRate > 0 ? output.sampleRate : 48_000
        let inLat: UInt32 = CA.get(aggregateID, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput, default: 0)
        let inSafety: UInt32 = CA.get(aggregateID, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput, default: 0)
        let outLat: UInt32 = CA.get(aggregateID, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, default: 0)
        let outSafety: UInt32 = CA.get(aggregateID, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput, default: 0)
        let devLat: UInt32 = CA.get(output.id, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, default: 0)
        lunaLog("latencias (cuadros): búfer \(bufferFrames), entrada agg \(inLat) + \(inSafety), salida agg \(outLat) + \(outSafety), salida del dispositivo \(devLat)")
        // El agregado reporta en la entrada la latencia del propio dispositivo (en Bluetooth es grande),
        // que existe igual sin Luna EQ: se descuenta.
        let extraIn = inLat > devLat ? inLat - devLat : 0
        return Double(bufferFrames + extraIn + inSafety) / sr * 1000
    }
}

/// Todo lo que usa el hilo de audio, reservado de antemano (sin memoria nueva en el callback).
final class RenderContext {
    struct LaneSpec {
        let engine: OpaquePointer
        let channels: Int
        let isApp: Bool
    }

    private let engines: UnsafeMutableBufferPointer<OpaquePointer?>
    private let channels: UnsafeMutableBufferPointer<Int>
    private let scratch: UnsafeMutablePointer<Float>
    private let laneCount: Int
    private let maxFrames: Int
    private let maxChannels = 8
    // Diagnóstico: lo escribe el hilo de audio, lo lee el principal (solo para el registro).
    private var diagCalls = 0
    private var diagInputs = -1
    private var diagInputChannels = (0, 0, 0, 0)
    private var diagOutputs = -1
    private var diagOutputChannels = 0
    private var diagFrames = 0

    var diagnostics: String {
        "llamadas \(diagCalls), búferes de entrada \(diagInputs) \(diagInputChannels), salida \(diagOutputs) búferes / \(diagOutputChannels) canales, \(diagFrames) cuadros, carriles \(laneCount)"
    }

    init(lanes: [LaneSpec], maxFrames: Int, outputChannels: Int) {
        laneCount = lanes.count
        self.maxFrames = maxFrames
        engines = .allocate(capacity: max(lanes.count, 1))
        channels = .allocate(capacity: max(lanes.count, 1))
        for (i, l) in lanes.enumerated() {
            engines[i] = l.engine
            channels[i] = min(l.channels, maxChannels)
        }
        scratch = .allocate(capacity: maxFrames * maxChannels)
    }

    deinit {
        engines.deallocate()
        channels.deallocate()
        scratch.deallocate()
    }

    /// Hilo de audio. Los taps llegan como los últimos búferes de entrada del agregado,
    /// en el mismo orden en que se crearon.
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        diagCalls &+= 1
        if diagCalls == 10 {
            diagInputs = ins.count
            diagInputChannels = (ins.count > 0 ? Int(ins[0].mNumberChannels) : 0, ins.count > 1 ? Int(ins[1].mNumberChannels) : 0,
                                 ins.count > 2 ? Int(ins[2].mNumberChannels) : 0, ins.count > 3 ? Int(ins[3].mNumberChannels) : 0)
            diagOutputs = outs.count
            diagOutputChannels = outs.reduce(0) { $0 + Int($1.mNumberChannels) }
            diagFrames = ins.count > 0 ? Int(ins[ins.count - 1].mDataByteSize) / 4 / max(1, Int(ins[ins.count - 1].mNumberChannels)) : 0
        }

        for b in outs {
            if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
        }
        let first = ins.count - laneCount
        guard first >= 0 else { return }

        for lane in 0..<laneCount {
            let buf = ins[first + lane]
            guard let src = buf.mData?.assumingMemoryBound(to: Float.self), let engine = engines[lane] else { continue }
            let ch = max(1, Int(buf.mNumberChannels))
            let frames = min(Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * ch), maxFrames)
            let used = min(ch, maxChannels)
            // Copia a un búfer propio (la entrada es de solo lectura) y procesa en el lugar.
            if ch == used {
                memcpy(scratch, src, frames * ch * MemoryLayout<Float>.size)
            } else {
                for f in 0..<frames {
                    for c in 0..<used { scratch[f * used + c] = src[f * ch + c] }
                }
            }
            luna_engine_process_interleaved(engine, scratch, scratch, UInt32(used), UInt32(frames))

            // Suma a la salida: el canal c del tap va al canal c de la salida.
            var base = 0
            for ob in outs {
                let n = Int(ob.mNumberChannels)
                guard n > 0, let dst = ob.mData?.assumingMemoryBound(to: Float.self) else { base += n; continue }
                let outFrames = min(frames, Int(ob.mDataByteSize) / (MemoryLayout<Float>.size * n))
                for c in 0..<n {
                    let srcCh = base + c
                    if srcCh >= used { break }
                    var f = 0
                    while f < outFrames {
                        dst[f * n + c] += scratch[f * used + srcCh]
                        f += 1
                    }
                }
                base += n
            }
        }
    }
}
