// luna_dsp.h — API en C del motor de audio de Luna EQ para Mac (Rust).
// Hilo de audio: solo luna_engine_process y luna_engine_process_interleaved.
// Todo lo demás se llama desde el hilo de control (UI, perfiles).
// Licencia: GPL-3.0-or-later.

#ifndef LUNA_DSP_H
#define LUNA_DSP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LunaEngine LunaEngine;

LunaEngine *luna_engine_new(double sample_rate);
void luna_engine_free(LunaEngine *engine);

/// Perfil en JSON (ver README). Devuelve 0 si es válido, -1 si no.
int32_t luna_engine_set_profile_json(const LunaEngine *engine, const uint8_t *json, size_t len);
void luna_engine_set_sample_rate(const LunaEngine *engine, double sample_rate);
/// groups: NULL para el orden estándar (L R C LFE Ls Rs Lrs Rrs); 0 principal, 1 centro, 2 traseros.
void luna_engine_set_channels(const LunaEngine *engine, uint32_t channels, const uint8_t *groups);
void luna_engine_set_bypass(const LunaEngine *engine, bool bypass);
float luna_engine_take_peak_db(const LunaEngine *engine);
/// Tono inaudible de 25 Hz para que audífonos Bluetooth no se duerman en partes bajas. db <= -120 lo apaga.
void luna_engine_set_keepalive_db(const LunaEngine *engine, float db);
void luna_engine_collect(const LunaEngine *engine);

/// Tiempo real. Procesa en el lugar `channels` búferes separados de `frames` muestras.
void luna_engine_process(const LunaEngine *engine, float *const *buffers, uint32_t channels, uint32_t frames);
/// Tiempo real. Audio intercalado; input y output pueden ser el mismo búfer.
void luna_engine_process_interleaved(const LunaEngine *engine, const float *input, float *output,
                                     uint32_t channels, uint32_t frames);

/// Curva del perfil en dB (capas principales + preamp). realized = respuesta real de los biquads.
int32_t luna_profile_curve(const uint8_t *json, size_t len, double sample_rate, bool realized,
                           const double *freqs, double *out, size_t n);
/// Curva de una sola capa (JSON de capa).
int32_t luna_layer_curve(const uint8_t *json, size_t len, double sample_rate,
                         const double *freqs, double *out, size_t n);
/// Curva de un punto. kind: 0 peak, 1 low shelf, 2 high shelf, 3 low pass, 4 high pass, 5 band pass, 6 notch.
void luna_band_curve(uint32_t kind, double freq, double gain, double q, double sample_rate,
                     const double *freqs, double *out, size_t n);

/// Capa (JSON) -> lista de puntos paramétricos (JSON) que suenan igual. Liberar con luna_string_free.
char *luna_fit_layer(const uint8_t *json, size_t len, uint32_t max_filters);
/// ParametricEQ.txt de AutoEq -> JSON {"preampDb":…, "layer":{…}} o {"error":"…"}.
char *luna_autoeq_parse(const uint8_t *txt, size_t len, const uint8_t *name, size_t name_len);
void luna_string_free(char *s);

#ifdef __cplusplus
}
#endif

#endif
