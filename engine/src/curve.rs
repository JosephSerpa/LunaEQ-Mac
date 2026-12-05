//! Curvas de las capas y cómo se mezclan.
//!
//! Mezcla de capas (de abajo hacia arriba, sobre la curva acumulada `acc` en dB;
//! `c` es la curva de la capa en dB):
//! - Add:      acc + c
//! - Subtract: acc − c
//! - Multiply: acc × 10^(c/20). Una capa a 0 dB no cambia nada; una a +6 dB duplica
//!   lo que ya subía o bajaba debajo; una muy negativa lo aplana.
//! - Over:     la capa tapa lo de abajo donde se aparta de 0 dB (transición suave en 0,5 dB).
//!
//! La opacidad mezcla entre la curva de antes y la de después. La primera capa
//! activa siempre se suma (no hay nada debajo).
//!
//! Para el audio todo termina en biquads (filtros IIR, sin latencia añadida):
//! - Si solo hay capas paramétricas con Add o Subtract, la cascada es exacta.
//! - Si no, se calcula la curva final y se ajusta a biquads con [`crate::fit`].

use crate::biquad::{self, Coeffs};
use crate::fit;
use crate::model::{Band, Blend, Layer, LayerKind, FREQ_MAX, FREQ_MIN};

/// Frecuencias en escala logarítmica de 20 Hz a 20 kHz.
pub fn log_freqs(n: usize) -> Vec<f64> {
    let (lo, hi) = (FREQ_MIN.log10(), FREQ_MAX.log10());
    (0..n)
        .map(|i| 10f64.powf(lo + (hi - lo) * i as f64 / (n.max(2) - 1) as f64))
        .collect()
}

/// Interpola los puntos dibujados (frecuencia, dB) en escala logarítmica.
pub fn pen_curve(points: &[[f64; 2]], freqs: &[f64]) -> Vec<f64> {
    let mut pts: Vec<[f64; 2]> = points
        .iter()
        .filter(|p| p[0].is_finite() && p[1].is_finite() && p[0] > 0.0)
        .map(|p| [p[0].log10(), p[1].clamp(-30.0, 30.0)])
        .collect();
    pts.sort_by(|a, b| a[0].total_cmp(&b[0]));
    if pts.is_empty() {
        return vec![0.0; freqs.len()];
    }
    freqs
        .iter()
        .map(|&f| {
            let x = f.log10();
            if x <= pts[0][0] {
                return pts[0][1];
            }
            if x >= pts[pts.len() - 1][0] {
                return pts[pts.len() - 1][1];
            }
            let i = pts.partition_point(|p| p[0] <= x).max(1);
            let (a, b) = (pts[i - 1], pts[i]);
            let t = if b[0] > a[0] { (x - a[0]) / (b[0] - a[0]) } else { 0.0 };
            // Interpolación coseno: sin esquinas, como un trazo de lápiz.
            let s = (1.0 - (t * std::f64::consts::PI).cos()) / 2.0;
            a[1] + (b[1] - a[1]) * s
        })
        .collect()
}

/// Curva de una capa sola (sin opacidad ni mezcla).
pub fn layer_curve(layer: &Layer, sample_rate: f64, freqs: &[f64]) -> Vec<f64> {
    match layer.kind {
        LayerKind::Pen => pen_curve(&layer.points, freqs),
        LayerKind::Parametric => {
            let mut out = vec![0.0; freqs.len()];
            let mut tmp = vec![0.0; freqs.len()];
            for b in layer.bands.iter().filter(|b| b.is_active()) {
                biquad::band_curve(b, sample_rate, freqs, &mut tmp);
                for (o, t) in out.iter_mut().zip(&tmp) {
                    *o += t.max(-60.0);
                }
            }
            out
        }
    }
}

fn blend_one(acc: f64, c: f64, blend: Blend, opacity: f64) -> f64 {
    let mixed = match blend {
        Blend::Add => acc + c,
        Blend::Subtract => acc - c,
        Blend::Multiply => acc * 10f64.powf(c.clamp(-40.0, 20.0) / 20.0),
        Blend::Over => {
            let w = (c.abs() / 0.5).min(1.0);
            acc * (1.0 - w) + c * w
        }
    };
    acc + (mixed - acc) * opacity.clamp(0.0, 1.0)
}

/// Curva ideal de un grupo de capas (lo que el usuario ve que pidió), sin preamp.
pub fn layers_curve(layers: &[Layer], sample_rate: f64, freqs: &[f64]) -> Vec<f64> {
    let mut acc = vec![0.0; freqs.len()];
    let mut first = true;
    for layer in layers.iter().filter(|l| l.enabled) {
        let c = layer_curve(layer, sample_rate, freqs);
        let blend = if first { Blend::Add } else { layer.blend };
        for (a, v) in acc.iter_mut().zip(&c) {
            *a = blend_one(*a, *v, blend, layer.opacity);
        }
        first = false;
    }
    acc
}

/// Si las capas se pueden hacer como una cascada exacta de biquads, devuelve los puntos.
pub fn exact_bands(layers: &[Layer]) -> Option<Vec<Band>> {
    let mut out = Vec::new();
    let mut first = true;
    for layer in layers.iter().filter(|l| l.enabled) {
        if layer.kind != LayerKind::Parametric {
            return None;
        }
        let blend = if first { Blend::Add } else { layer.blend };
        first = false;
        let sign = match blend {
            Blend::Add => 1.0,
            Blend::Subtract => -1.0,
            _ => return None,
        };
        let op = layer.opacity.clamp(0.0, 1.0);
        for b in layer.bands.iter().filter(|b| b.is_active()) {
            if b.kind.uses_gain() {
                out.push(Band { gain: b.gain * sign * op, ..*b });
            } else if sign > 0.0 && op >= 0.999 {
                out.push(*b);
            } else {
                // Un corte restado o a media opacidad no tiene un biquad exacto.
                return None;
            }
        }
    }
    Some(out)
}

/// Grilla usada para ajustar curvas a biquads.
pub const FIT_POINTS: usize = 160;
/// Máximo de filtros que puede usar un ajuste (Pen, Multiply, Over).
pub const FIT_MAX_FILTERS: usize = 16;

/// Convierte las capas en la lista de biquads que se aplica al audio.
pub fn resolve(layers: &[Layer], sample_rate: f64) -> Vec<Coeffs> {
    if let Some(bands) = exact_bands(layers) {
        return bands.iter().map(|b| biquad::design(b, sample_rate)).collect();
    }
    let freqs = log_freqs(FIT_POINTS);
    let target = layers_curve(layers, sample_rate, &freqs);
    fit::fit_curve(&freqs, &target, sample_rate, FIT_MAX_FILTERS)
        .iter()
        .map(|b| biquad::design(b, sample_rate))
        .collect()
}

/// Respuesta real (dB) de una lista de biquads.
pub fn coeffs_curve(coeffs: &[Coeffs], sample_rate: f64, freqs: &[f64]) -> Vec<f64> {
    freqs
        .iter()
        .map(|&f| coeffs.iter().map(|c| biquad::magnitude_db(c, sample_rate, f)).sum())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::FilterType;

    fn layer(bands: Vec<Band>, blend: Blend) -> Layer {
        Layer { blend, ..Layer::parametric(bands) }
    }

    #[test]
    fn add_and_subtract_stay_exact() {
        let layers = vec![
            layer(vec![Band::peak(100.0, 6.0, 1.0)], Blend::Add),
            layer(vec![Band::peak(100.0, 2.0, 1.0)], Blend::Subtract),
        ];
        let bands = exact_bands(&layers).expect("exacto");
        assert_eq!(bands.len(), 2);
        assert_eq!(bands[1].gain, -2.0);
        let freqs = log_freqs(64);
        let ideal = layers_curve(&layers, 48_000.0, &freqs);
        let real = coeffs_curve(&resolve(&layers, 48_000.0), 48_000.0, &freqs);
        for (a, b) in ideal.iter().zip(&real) {
            assert!((a - b).abs() < 1e-6);
        }
    }

    #[test]
    fn multiply_goes_through_the_fit() {
        let layers = vec![
            layer(vec![Band::peak(1000.0, 6.0, 1.0)], Blend::Add),
            layer(
                vec![Band { kind: FilterType::LowShelf, freq: 2000.0, gain: 6.0, q: 0.71, enabled: true }],
                Blend::Multiply,
            ),
        ];
        assert!(exact_bands(&layers).is_none());
        let freqs = log_freqs(FIT_POINTS);
        let ideal = layers_curve(&layers, 48_000.0, &freqs);
        let real = coeffs_curve(&resolve(&layers, 48_000.0), 48_000.0, &freqs);
        let max_err = ideal.iter().zip(&real).map(|(a, b)| (a - b).abs()).fold(0.0, f64::max);
        assert!(max_err < 1.0, "error máximo {max_err} dB");
    }

    #[test]
    fn pen_interpolates_between_points() {
        let freqs = [20.0, 100.0, 1000.0, 10_000.0, 20_000.0];
        let c = pen_curve(&[[100.0, 0.0], [10_000.0, 10.0]], &freqs);
        assert_eq!(c[0], 0.0);
        assert!((c[2] - 5.0).abs() < 1e-9);
        assert_eq!(c[4], 10.0);
    }
}
