//! Matemática de los filtros (RBJ Audio EQ Cookbook). Es la misma de Luna Player
//! (`EqMath.coefficients` en EqModel.kt), así las curvas coinciden en las dos apps.

use crate::model::{Band, FilterType};
use std::f64::consts::PI;

/// Coeficientes normalizados (a0 = 1).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Coeffs {
    pub b0: f64,
    pub b1: f64,
    pub b2: f64,
    pub a1: f64,
    pub a2: f64,
}

impl Coeffs {
    pub const IDENTITY: Coeffs = Coeffs { b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0 };
}

pub fn design(band: &Band, sample_rate: f64) -> Coeffs {
    let f = band.freq.clamp(10.0, sample_rate * 0.45);
    let gain_db = if band.kind.uses_gain() { band.gain } else { 0.0 };
    let q = band.q.max(0.05);
    let a = 10f64.powf(gain_db / 40.0);
    let w0 = 2.0 * PI * f / sample_rate;
    let cw = w0.cos();
    let sw = w0.sin();
    let alpha = sw / (2.0 * q);

    let (b0, b1, b2, a0, a1, a2) = match band.kind {
        FilterType::Peak => (
            1.0 + alpha * a,
            -2.0 * cw,
            1.0 - alpha * a,
            1.0 + alpha / a,
            -2.0 * cw,
            1.0 - alpha / a,
        ),
        FilterType::LowPass => (
            (1.0 - cw) / 2.0,
            1.0 - cw,
            (1.0 - cw) / 2.0,
            1.0 + alpha,
            -2.0 * cw,
            1.0 - alpha,
        ),
        FilterType::HighPass => (
            (1.0 + cw) / 2.0,
            -(1.0 + cw),
            (1.0 + cw) / 2.0,
            1.0 + alpha,
            -2.0 * cw,
            1.0 - alpha,
        ),
        FilterType::BandPass => (alpha, 0.0, -alpha, 1.0 + alpha, -2.0 * cw, 1.0 - alpha),
        FilterType::Notch => (1.0, -2.0 * cw, 1.0, 1.0 + alpha, -2.0 * cw, 1.0 - alpha),
        FilterType::LowShelf => {
            let beta = 2.0 * a.sqrt() * alpha;
            (
                a * ((a + 1.0) - (a - 1.0) * cw + beta),
                2.0 * a * ((a - 1.0) - (a + 1.0) * cw),
                a * ((a + 1.0) - (a - 1.0) * cw - beta),
                (a + 1.0) + (a - 1.0) * cw + beta,
                -2.0 * ((a - 1.0) + (a + 1.0) * cw),
                (a + 1.0) + (a - 1.0) * cw - beta,
            )
        }
        FilterType::HighShelf => {
            let beta = 2.0 * a.sqrt() * alpha;
            (
                a * ((a + 1.0) + (a - 1.0) * cw + beta),
                -2.0 * a * ((a - 1.0) + (a + 1.0) * cw),
                a * ((a + 1.0) + (a - 1.0) * cw - beta),
                (a + 1.0) - (a - 1.0) * cw + beta,
                2.0 * ((a - 1.0) - (a + 1.0) * cw),
                (a + 1.0) - (a - 1.0) * cw - beta,
            )
        }
    };
    Coeffs { b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0 }
}

/// Respuesta en dB de un biquad en una frecuencia.
pub fn magnitude_db(c: &Coeffs, sample_rate: f64, freq: f64) -> f64 {
    let w = 2.0 * PI * freq / sample_rate;
    let (cw, sw) = (w.cos(), w.sin());
    let (c2, s2) = ((2.0 * w).cos(), (2.0 * w).sin());
    let nr = c.b0 + c.b1 * cw + c.b2 * c2;
    let ni = -(c.b1 * sw + c.b2 * s2);
    let dr = 1.0 + c.a1 * cw + c.a2 * c2;
    let di = -(c.a1 * sw + c.a2 * s2);
    let mag2 = (nr * nr + ni * ni) / (dr * dr + di * di);
    10.0 * mag2.max(1e-12).log10()
}

/// Respuesta de un punto en una lista de frecuencias.
pub fn band_curve(band: &Band, sample_rate: f64, freqs: &[f64], out: &mut [f64]) {
    let c = design(band, sample_rate);
    for (o, &f) in out.iter_mut().zip(freqs) {
        *o = magnitude_db(&c, sample_rate, f);
    }
}

/// Estado de un biquad en forma directa II transpuesta (estable en f64).
#[derive(Debug, Clone, Copy, Default)]
pub struct State {
    pub z1: f64,
    pub z2: f64,
}

#[inline(always)]
pub fn tick(c: &Coeffs, s: &mut State, x: f64) -> f64 {
    let y = c.b0 * x + s.z1;
    s.z1 = c.b1 * x - c.a1 * y + s.z2;
    s.z2 = c.b2 * x - c.a2 * y;
    y
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peak_hits_its_gain_at_center() {
        let b = Band::peak(1000.0, 6.0, 1.0);
        let c = design(&b, 48_000.0);
        assert!((magnitude_db(&c, 48_000.0, 1000.0) - 6.0).abs() < 1e-6);
        assert!(magnitude_db(&c, 48_000.0, 20.0).abs() < 0.1);
    }

    #[test]
    fn negated_peak_is_exact_inverse() {
        let fs = 48_000.0;
        let up = design(&Band::peak(300.0, 7.5, 2.0), fs);
        let down = design(&Band::peak(300.0, -7.5, 2.0), fs);
        for f in [30.0, 120.0, 300.0, 900.0, 5000.0] {
            let sum = magnitude_db(&up, fs, f) + magnitude_db(&down, fs, f);
            assert!(sum.abs() < 1e-9, "{f} Hz -> {sum}");
        }
    }

    #[test]
    fn shelves_reach_gain_far_away() {
        let fs = 48_000.0;
        let lo = Band { kind: FilterType::LowShelf, freq: 200.0, gain: 5.0, q: 0.71, enabled: true };
        let hi = Band { kind: FilterType::HighShelf, freq: 4000.0, gain: -4.0, q: 0.71, enabled: true };
        assert!((magnitude_db(&design(&lo, fs), fs, 20.0) - 5.0).abs() < 0.1);
        assert!((magnitude_db(&design(&hi, fs), fs, 19_000.0) + 4.0).abs() < 0.2);
    }
}
