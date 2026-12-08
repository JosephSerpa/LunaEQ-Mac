<p align="center"><img src="app/Resources/Icon/AppIcon-1024.png" width="160" alt="Ícono de Luna EQ"></p>

# Luna EQ para Mac

Ecualizador de sistema para macOS con el estilo y la forma de usar de [Luna Player](https://github.com/JosephSerpa/LunaPlayer).
Ecualiza todo lo que suena en el Mac, cambia de perfil solo según el dispositivo de salida y deja que cada app tenga su propio perfil.

- **Sin drivers:** usa los *process taps* de Core Audio (macOS 14.2+). No hace falta BlackHole.
- **Poco delay:** todo el procesamiento son filtros IIR (biquads), que no añaden latencia. El único delay es el búfer de audio (128 a 1024 muestras, se elige en la app).
- **Poca memoria:** el motor de audio está en Rust, sin reservar memoria en el hilo de audio.

## Funciones

| Función | Detalle |
| --- | --- |
| EQ paramétrico | Hasta 16 puntos por capa: campana, low/high shelf, paso bajo/alto/banda y notch, cada uno con su dibujo en el selector. Ganancia ±20 dB, Q 0,3–8. Misma matemática que Luna Player. |
| Modo Pen | Como la pluma de Illustrator: clic para poner anclas, arrastrarlas, manejadores para la inclinación y puntos suaves o en esquina (Opción+clic). Se convierte en biquads, así que tampoco añade delay. |
| Capas | Varias capas con Sumar, Restar, Multiplicar o Encima, y opacidad. Sumar y Restar son exactas; las otras se ajustan con filtros. |
| Preamp, volumen extra y limitador | Preamp ±20 dB (se pone rojo si satura), volumen extra 0–20 dB y limitador suave. |
| Perfiles | Los de fábrica de Luna Player, más los tuyos. Auto-save, duplicar, renombrar, importar y exportar en JSON. |
| Perfil por dispositivo | Al cambiar a audífonos, DAC o parlantes, se pone su perfil. |
| Perfil por app | Lista simple por nombre de app con su perfil. En ⋯: perfil solo en un dispositivo, modo juego, editar y restablecer. |
| Modo juego | Apps excluidas: suenan directo, sin EQ y sin delay añadido. Perfil «Juegos: pasos» de fábrica. |
| 5.1 / 7.1 | Hasta 8 canales; el centro y los traseros pueden tener capas propias. |
| AutoEQ | Importa archivos `ParametricEQ.txt` de [AutoEq](https://github.com/jaakkopasanen/AutoEq). |
| Barra de menú | Ícono de luna con ajustes rápidos: encendido, dispositivo y delay, curva actual, perfiles en un toque, preamp y perfil de las apps que suenan. |
| Sin cortes en Bluetooth | Muchos audífonos Bluetooth se «duermen» en partes muy bajas y cortan el inicio de lo que sigue. Luna EQ suma un tono de 25 Hz casi inaudible para mantenerlos despiertos (Dispositivos y apps → Evitar cortes en partes bajas). |
| Interfaz minimalista | Una sola barra arriba, junto a los botones de la ventana: pestañas, perfil (con auto-save, importar y exportar), Parametric/Pen, puntos, dispositivo con su delay y encendido. |
| Abrir al iniciar sesión | En Dispositivos y apps → General. |
| Idiomas | Español e inglés (según el idioma del sistema). |

**Prioridad de perfiles:** app en este dispositivo → app → dispositivo → global.

## Requisitos

- Mac con Apple Silicon y macOS 15 o posterior (probada en macOS 27.2).
- Las Command Line Tools: `xcode-select --install`
- Rust: <https://rustup.rs>

## Compilar

```bash
git clone https://github.com/JosephSerpa/LunaEQ-Mac.git
cd LunaEQ-Mac
./scripts/build.sh --install
```

Con `--install` la app se copia a `~/Applications/Luna EQ.app` y se abre. Sin esa opción queda en `build/Luna EQ.app`.
No hace falta Xcode completo: bastan las Command Line Tools (`xcode-select --install`) y Rust.

La primera vez macOS pide permiso para capturar el audio del sistema. Si no aparece o no se oye nada:
**Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema → activa Luna EQ.**

Con firma ad-hoc (la que usa el script por defecto), macOS puede volver a pedir el permiso después de cada compilación.
Para evitarlo, firma con tu certificado gratuito de desarrollo:

```bash
security find-identity -v -p codesigning          # copia el nombre "Apple Development: …"
SIGN_ID="Apple Development: Tu Nombre (XXXXXXXXXX)" ./scripts/build.sh
```

Si la descargas ya compilada desde GitHub, ábrela con **clic derecho → Abrir** la primera vez.

## Cómo funciona

```
apps ──► process taps (mute-when-tapped) ──► aggregate device privado ──► IOProc
                                                                          │
                       motor Rust por fuente: biquads + preamp + limitador │
                                                                          ▼
                                                   audífonos / DAC / parlantes
```

- Un **tap global** captura todo menos Luna EQ, las apps excluidas y las apps con perfil propio.
- Cada **app con perfil propio** tiene su tap y su motor. Todo se suma en la salida.
- La UI y el gestor de perfiles solo cambian parámetros: el hilo de audio nunca espera ni reserva memoria.

| Carpeta | Qué hay |
| --- | --- |
| `engine/` | Motor DSP en Rust (`luna_dsp`): biquads, capas, ajuste de curvas, AutoEQ y la API en C (`include/luna_dsp.h`). `cargo test` corre 16 pruebas. |
| `app/Sources/LunaEQ/Audio` | Core Audio: dispositivos, procesos, taps, aggregate device e IOProc. |
| `app/Sources/LunaEQ/Model` | Perfiles, reglas y guardado (`~/Library/Application Support/LunaEQ/luna-eq.json`). |
| `app/Sources/LunaEQ/UI` | Interfaz SwiftUI estilo Luna. |

### Formato de un perfil

```json
{
  "name": "SPACE TRAVEL 2",
  "preampDb": -3,
  "boostDb": 0,
  "limiter": true,
  "limiterCeilingDb": -1,
  "layers": [
    { "name": "Base", "kind": "parametric", "blend": "add", "opacity": 1,
      "bands": [ { "type": "peak", "freq": 127, "gain": 3.5, "q": 0.5 } ] },
    { "name": "Dibujo", "kind": "pen", "blend": "multiply", "opacity": 0.8,
      "points": [ [100, 2], [1000, -1], [8000, 3] ] }
  ],
  "centerLayers": [],
  "surroundLayers": []
}
```

Tipos de filtro: `peak`, `lowShelf`, `highShelf`, `lowPass`, `highPass`, `bandPass`, `notch`.
Mezclas: `add`, `subtract`, `multiply`, `over`.

## Pruebas

```bash
./scripts/test-core.sh                                         # motor + puente Swift ↔ Rust + perfiles (macOS o Linux)
cargo run --release --example bench --manifest-path engine/Cargo.toml   # costo de CPU y tiempo del ajuste Pen
```

En un servidor x86 el motor usa 0,34 % de un núcleo con 8 filtros en estéreo a 48 kHz, y ajustar un dibujo de Pen tarda unos 35 ms.

## Estado

Versión 0.2, probada en un Mac mini con macOS 27.2. El delay añadido medido es de 5,8 ms con búfer de 256 a 44,1 kHz
(la latencia propia de un dispositivo Bluetooth no cuenta: existe igual sin Luna EQ).

## Licencia

GPL-3.0-or-later. Ver [LICENSE](LICENSE).

Las fuentes Outfit y Sora (en `app/Resources/Fonts`) son de Google Fonts y tienen licencia
[SIL Open Font License 1.1](https://openfontlicense.org).
