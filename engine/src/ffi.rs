//! API en C para Swift. Ver `include/luna_dsp.h`.
//!
//! Hilo de audio: solo `luna_engine_process*`. Todo lo demás va en el hilo de control.

use crate::autoeq;
use crate::biquad;
use crate::curve;
use crate::engine::{default_groups, Engine, MAX_CHANNELS};
use crate::model::{Band, FilterType, Profile};
use std::ffi::{c_char, CString};
use std::slice;

unsafe fn text<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    std::str::from_utf8(slice::from_raw_parts(ptr, len)).ok()
}

#[no_mangle]
pub extern "C" fn luna_engine_new(sample_rate: f64) -> *mut Engine {
    Box::into_raw(Box::new(Engine::new(sample_rate)))
}

/// # Safety
/// `e` viene de `luna_engine_new` y el audio ya no lo usa.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_free(e: *mut Engine) {
    if !e.is_null() {
        drop(Box::from_raw(e));
    }
}

/// Devuelve 0 si el JSON es válido, −1 si no (el perfil anterior sigue sonando).
/// # Safety
/// `json` apunta a `len` bytes UTF-8.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_set_profile_json(e: *const Engine, json: *const u8, len: usize) -> i32 {
    let (Some(e), Some(t)) = (e.as_ref(), text(json, len)) else { return -1 };
    match Profile::from_json(t) {
        Ok(p) => {
            e.set_profile(p);
            0
        }
        Err(_) => -1,
    }
}

/// # Safety
/// `e` válido.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_set_sample_rate(e: *const Engine, sample_rate: f64) {
    if let Some(e) = e.as_ref() {
        e.set_sample_rate(sample_rate);
    }
}

/// Grupos por canal (0 principal, 1 centro, 2 traseros). `groups == NULL` usa el orden
/// estándar para `channels` canales.
/// # Safety
/// `groups` es NULL o apunta a `channels` bytes.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_set_channels(e: *const Engine, channels: u32, groups: *const u8) {
    let Some(e) = e.as_ref() else { return };
    let n = (channels as usize).min(MAX_CHANNELS);
    if groups.is_null() {
        e.set_channel_groups(&default_groups(n)[..n]);
    } else {
        e.set_channel_groups(slice::from_raw_parts(groups, n));
    }
}

/// # Safety
/// `e` válido.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_set_bypass(e: *const Engine, bypass: bool) {
    if let Some(e) = e.as_ref() {
        e.set_bypass(bypass);
    }
}

/// Tono inaudible (25 Hz) para que audífonos Bluetooth no se duerman en partes bajas.
/// `db` <= -120 lo apaga.
/// # Safety
/// `e` válido.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_set_keepalive_db(e: *const Engine, db: f32) {
    if let Some(e) = e.as_ref() {
        e.set_keepalive_db(db);
    }
}

/// # Safety
/// `e` válido.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_take_peak_db(e: *const Engine) -> f32 {
    e.as_ref().map(|e| e.take_peak_db()).unwrap_or(-120.0)
}

/// Libera cadenas viejas. Llamar de vez en cuando desde el hilo de control.
/// # Safety
/// `e` válido.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_collect(e: *const Engine) {
    if let Some(e) = e.as_ref() {
        e.collect_garbage();
    }
}

/// Procesa en el lugar canales separados. Tiempo real.
/// # Safety
/// `buffers` tiene `channels` punteros a `frames` floats cada uno.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_process(e: *const Engine, buffers: *const *mut f32, channels: u32, frames: u32) {
    let Some(e) = e.as_ref() else { return };
    if buffers.is_null() {
        return;
    }
    let n = (channels as usize).min(MAX_CHANNELS);
    let ptrs = slice::from_raw_parts(buffers, n);
    let mut chans: [&mut [f32]; MAX_CHANNELS] = Default::default();
    for (i, p) in ptrs.iter().enumerate() {
        if p.is_null() {
            return;
        }
        chans[i] = slice::from_raw_parts_mut(*p, frames as usize);
    }
    e.process(&mut chans[..n], frames as usize);
}

/// Procesa audio intercalado (L R L R …) de `input` a `output` (pueden ser el mismo).
/// Usa un búfer en la pila de hasta 1024 cuadros por vuelta. Tiempo real.
/// # Safety
/// `input` y `output` tienen `frames * channels` floats.
#[no_mangle]
pub unsafe extern "C" fn luna_engine_process_interleaved(
    e: *const Engine,
    input: *const f32,
    output: *mut f32,
    channels: u32,
    frames: u32,
) {
    let Some(e) = e.as_ref() else { return };
    if input.is_null() || output.is_null() || channels == 0 {
        return;
    }
    const BLOCK: usize = 1024;
    let total_ch = channels as usize;
    let nch = total_ch.min(MAX_CHANNELS);
    let input = slice::from_raw_parts(input, frames as usize * total_ch);
    let output = slice::from_raw_parts_mut(output, frames as usize * total_ch);
    let mut planar = [[0f32; BLOCK]; MAX_CHANNELS];
    let mut done = 0usize;
    while done < frames as usize {
        let len = BLOCK.min(frames as usize - done);
        for f in 0..len {
            for (c, plane) in planar.iter_mut().enumerate().take(nch) {
                plane[f] = input[(done + f) * total_ch + c];
            }
        }
        {
            let mut refs: [&mut [f32]; MAX_CHANNELS] = Default::default();
            for (r, plane) in refs.iter_mut().zip(planar.iter_mut()).take(nch) {
                *r = &mut plane[..len];
            }
            e.process(&mut refs[..nch], len);
        }
        for f in 0..len {
            for c in 0..total_ch {
                let i = (done + f) * total_ch + c;
                output[i] = if c < nch { planar[c][f] } else { input[i] };
            }
        }
        done += len;
    }
}

/// Curva ideal de un perfil (capas principales + preamp), en dB, para la gráfica.
/// Devuelve 0 o −1 si el JSON no es válido.
/// # Safety
/// `freqs` y `out` tienen `n` elementos.
#[no_mangle]
pub unsafe extern "C" fn luna_profile_curve(
    json: *const u8,
    len: usize,
    sample_rate: f64,
    realized: bool,
    freqs: *const f64,
    out: *mut f64,
    n: usize,
) -> i32 {
    let Some(t) = text(json, len) else { return -1 };
    let Ok(p) = Profile::from_json(t) else { return -1 };
    if freqs.is_null() || out.is_null() {
        return -1;
    }
    let freqs = slice::from_raw_parts(freqs, n);
    let out = slice::from_raw_parts_mut(out, n);
    let curve = if realized {
        curve::coeffs_curve(&curve::resolve(&p.layers, sample_rate), sample_rate, freqs)
    } else {
        curve::layers_curve(&p.layers, sample_rate, freqs)
    };
    for (o, v) in out.iter_mut().zip(curve) {
        *o = v + p.preamp_db;
    }
    0
}

/// Curva de una capa sola (sin mezcla), para dibujar capas apagadas o de fondo.
/// # Safety
/// Igual que `luna_profile_curve`; `json` es una capa.
#[no_mangle]
pub unsafe extern "C" fn luna_layer_curve(
    json: *const u8,
    len: usize,
    sample_rate: f64,
    freqs: *const f64,
    out: *mut f64,
    n: usize,
) -> i32 {
    let Some(t) = text(json, len) else { return -1 };
    let Ok(layer) = serde_json::from_str::<crate::model::Layer>(t) else { return -1 };
    if freqs.is_null() || out.is_null() {
        return -1;
    }
    let freqs = slice::from_raw_parts(freqs, n);
    let out = slice::from_raw_parts_mut(out, n);
    for (o, v) in out.iter_mut().zip(curve::layer_curve(&layer, sample_rate, freqs)) {
        *o = v;
    }
    0
}

/// Curva de un punto (tipo 0 peak, 1 low shelf, 2 high shelf, 3 low pass,
/// 4 high pass, 5 band pass, 6 notch).
/// # Safety
/// `freqs` y `out` tienen `n` elementos.
#[no_mangle]
pub unsafe extern "C" fn luna_band_curve(
    kind: u32,
    freq: f64,
    gain: f64,
    q: f64,
    sample_rate: f64,
    freqs: *const f64,
    out: *mut f64,
    n: usize,
) {
    if freqs.is_null() || out.is_null() {
        return;
    }
    let band = Band { kind: FilterType::from_index(kind), freq, gain, q, enabled: true };
    biquad::band_curve(&band, sample_rate, slice::from_raw_parts(freqs, n), slice::from_raw_parts_mut(out, n));
}

/// Convierte una capa (por ejemplo, dibujada con Pen) en puntos paramétricos que suenan igual.
/// Devuelve JSON con la lista de puntos (`[{"type":…,"freq":…,"gain":…,"q":…}]`), o `[]`.
/// Liberar con `luna_string_free`.
/// # Safety
/// `json` apunta a `len` bytes UTF-8 con una capa.
#[no_mangle]
pub unsafe extern "C" fn luna_fit_layer(json: *const u8, len: usize, max_filters: u32) -> *mut c_char {
    let bands = text(json, len)
        .and_then(|t| serde_json::from_str::<crate::model::Layer>(t).ok())
        .map(|layer| {
            let fs = 48_000.0;
            let freqs = curve::log_freqs(curve::FIT_POINTS);
            let target = curve::layer_curve(&layer, fs, &freqs);
            crate::fit::fit_curve(&freqs, &target, fs, (max_filters as usize).clamp(1, 32))
        })
        .unwrap_or_default();
    let out = serde_json::to_string(&bands).unwrap_or_else(|_| "[]".into());
    CString::new(out).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}

/// Lee un ParametricEQ.txt de AutoEq. Devuelve JSON `{"preampDb":…,"layer":{…}}`
/// o `{"error":"…"}`. Liberar con `luna_string_free`.
/// # Safety
/// `txt` y `name` apuntan a UTF-8 de los largos indicados.
#[no_mangle]
pub unsafe extern "C" fn luna_autoeq_parse(
    txt: *const u8,
    len: usize,
    name: *const u8,
    name_len: usize,
) -> *mut c_char {
    let body = text(txt, len).unwrap_or("");
    let name = text(name, name_len).unwrap_or("AutoEQ");
    let json = match autoeq::parse(body, name) {
        Ok(r) => serde_json::to_string(&r).unwrap_or_else(|_| "{\"error\":\"json\"}".into()),
        Err(msg) => serde_json::json!({ "error": msg }).to_string(),
    };
    CString::new(json).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `s` viene de una función de esta librería.
#[no_mangle]
pub unsafe extern "C" fn luna_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_round_trip() {
        unsafe {
            let e = luna_engine_new(48_000.0);
            let json = br#"{"preampDb":-3,"layers":[{"kind":"parametric","bands":[{"type":"peak","freq":127,"gain":3.5,"q":0.5}]}]}"#;
            assert_eq!(luna_engine_set_profile_json(e, json.as_ptr(), json.len()), 0);
            assert_eq!(luna_engine_set_profile_json(e, b"nope".as_ptr(), 4), -1);
            luna_engine_set_channels(e, 2, std::ptr::null());
            let mut l = vec![0.1f32; 512];
            let mut r = vec![0.1f32; 512];
            let ptrs = [l.as_mut_ptr(), r.as_mut_ptr()];
            luna_engine_process(e, ptrs.as_ptr(), 2, 512);
            let mut inter = vec![0.1f32; 1024];
            let p = inter.as_mut_ptr();
            luna_engine_process_interleaved(e, p, p, 2, 512);
            let freqs = [127.0];
            let mut out = [0.0];
            assert_eq!(luna_profile_curve(json.as_ptr(), json.len(), 48_000.0, false, freqs.as_ptr(), out.as_mut_ptr(), 1), 0);
            assert!((out[0] - 0.5).abs() < 1e-6);
            let pen = br#"{"kind":"pen","points":[[100,4],[1000,-3],[8000,2]]}"#;
            let fitted = luna_fit_layer(pen.as_ptr(), pen.len(), 8);
            let text = std::ffi::CStr::from_ptr(fitted).to_str().unwrap().to_owned();
            luna_string_free(fitted);
            let bands: Vec<crate::model::Band> = serde_json::from_str(&text).unwrap();
            assert!(!bands.is_empty() && bands.len() <= 8);
            let s = luna_autoeq_parse(b"Filter 1: ON PK Fc 100 Hz Gain 2 dB Q 1".as_ptr(), 39, b"x".as_ptr(), 1);
            assert!(!s.is_null());
            luna_string_free(s);
            luna_engine_free(e);
        }
    }
}
