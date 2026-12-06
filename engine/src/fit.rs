//! Ajusta una curva cualquiera (dibujada con Pen, o el resultado de Multiply/Over)
//! a una lista corta de biquads. Así el audio sigue sin latencia añadida (no hay FIR).
//!
//! Método: shelves en los extremos, luego campanas donde más falta (búsqueda
//! voraz), y después un ajuste fino por coordenadas de ganancia, frecuencia y Q
//! que minimiza el error cuadrático en dB. Corre en el hilo de control, nunca en
//! el de audio.

use crate::biquad;
use crate::model::{Band, FilterType};

/// Error que ya no se escucha: no vale la pena agregar otro filtro.
const GOOD_ENOUGH_DB: f64 = 0.4;
/// Filtros más chicos que esto se descartan al final (correcciones inaudibles).
const PRUNE_DB: f64 = 0.4;

struct Fitter<'a> {
    freqs: &'a [f64],
    target: &'a [f64],
    fs: f64,
    bands: Vec<Band>,
    curves: Vec<Vec<f64>>,
}

impl<'a> Fitter<'a> {
    fn curve_of(&self, b: &Band) -> Vec<f64> {
        let mut out = vec![0.0; self.freqs.len()];
        biquad::band_curve(b, self.fs, self.freqs, &mut out);
        out
    }

    fn total_without(&self, skip: usize) -> Vec<f64> {
        let mut t = vec![0.0; self.freqs.len()];
        for (i, c) in self.curves.iter().enumerate() {
            if i != skip {
                for (a, v) in t.iter_mut().zip(c) {
                    *a += v;
                }
            }
        }
        t
    }

    fn residual(&self) -> Vec<f64> {
        let total = self.total_without(usize::MAX);
        self.target.iter().zip(&total).map(|(t, c)| t - c).collect()
    }

    fn error(base: &[f64], curve: &[f64], target: &[f64]) -> f64 {
        base.iter()
            .zip(curve)
            .zip(target)
            .map(|((b, c), t)| {
                let d = b + c - t;
                d * d
            })
            .sum()
    }

    fn push(&mut self, b: Band) {
        let c = self.curve_of(&b);
        self.bands.push(b);
        self.curves.push(c);
    }

    fn clamp(&self, b: &mut Band) {
        b.gain = b.gain.clamp(-24.0, 24.0);
        b.freq = b.freq.clamp(15.0, (self.fs * 0.45).min(22_000.0));
        b.q = b.q.clamp(0.2, 10.0);
    }

    /// Ajuste fino por coordenadas: prueba subir y bajar cada parámetro.
    fn refine(&mut self, rounds: usize) {
        let mut steps = [1.0f64, 0.08, 0.15]; // dB, log10(Hz), log10(Q)
        for _ in 0..rounds {
            let mut improved = false;
            for i in 0..self.bands.len() {
                let base = self.total_without(i);
                let mut best = Self::error(&base, &self.curves[i], self.target);
                for p in 0..3 {
                    for dir in [1.0, -1.0] {
                        let mut b = self.bands[i];
                        match p {
                            0 => b.gain += dir * steps[0],
                            1 => b.freq *= 10f64.powf(dir * steps[1]),
                            _ => b.q *= 10f64.powf(dir * steps[2]),
                        }
                        self.clamp(&mut b);
                        let c = self.curve_of(&b);
                        let e = Self::error(&base, &c, self.target);
                        if e < best - 1e-9 {
                            best = e;
                            self.bands[i] = b;
                            self.curves[i] = c;
                            improved = true;
                        }
                    }
                }
            }
            if !improved {
                for s in steps.iter_mut() {
                    *s *= 0.5;
                }
                if steps[0] < 0.01 {
                    break;
                }
            }
        }
    }
}

/// Ajusta `target` (dB en `freqs`) con como mucho `max_filters` biquads.
pub fn fit_curve(freqs: &[f64], target: &[f64], sample_rate: f64, max_filters: usize) -> Vec<Band> {
    assert_eq!(freqs.len(), target.len());
    if freqs.is_empty() || target.iter().all(|t| t.abs() < 0.05) || max_filters == 0 {
        return Vec::new();
    }
    let mut f = Fitter { freqs, target, fs: sample_rate, bands: Vec::new(), curves: Vec::new() };
    let last = target.len() - 1;

    if target[0].abs() > 0.5 && f.bands.len() < max_filters {
        f.push(Band { kind: FilterType::LowShelf, freq: 80.0, gain: target[0], q: 0.71, enabled: true });
    }
    if target[last].abs() > 0.5 && f.bands.len() < max_filters {
        f.push(Band { kind: FilterType::HighShelf, freq: 10_000.0, gain: target[last], q: 0.71, enabled: true });
    }
    if !f.bands.is_empty() {
        f.refine(30);
    }

    while f.bands.len() < max_filters {
        let r = f.residual();
        let (idx, g) = r
            .iter()
            .enumerate()
            .map(|(i, v)| (i, *v))
            .max_by(|a, b| a.1.abs().total_cmp(&b.1.abs()))
            .unwrap();
        if g.abs() < GOOD_ENOUGH_DB {
            break;
        }
        // Ancho: hasta donde el error cae a la mitad, a cada lado.
        let half = g.abs() / 2.0;
        let mut lo = idx;
        while lo > 0 && r[lo].abs() > half && r[lo].signum() == g.signum() {
            lo -= 1;
        }
        let mut hi = idx;
        while hi < last && r[hi].abs() > half && r[hi].signum() == g.signum() {
            hi += 1;
        }
        let bw_oct = (freqs[hi] / freqs[lo]).log2().max(0.1);
        let x = 2f64.powf(bw_oct);
        let q = (x.sqrt() / (x - 1.0)).clamp(0.3, 8.0);
        f.push(Band::peak(freqs[idx], g, q));
        f.refine(20);
    }
    f.refine(60);
    // Se quitan los filtros mínimos y se reajusta el resto: menos puntos, igual sonido.
    let before = f.bands.len();
    let keep: Vec<bool> = f.bands.iter().map(|b| b.gain.abs() >= PRUNE_DB).collect();
    if keep.iter().any(|k| !k) {
        let mut i = 0;
        f.bands.retain(|_| { let k = keep[i]; i += 1; k });
        let mut j = 0;
        f.curves.retain(|_| { let k = keep[j]; j += 1; k });
        if f.bands.len() < before {
            f.refine(40);
        }
    }
    f.bands
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::curve::{coeffs_curve, log_freqs, pen_curve};

    #[test]
    fn fits_a_drawn_curve_within_a_db() {
        let freqs = log_freqs(160);
        let target = pen_curve(
            &[[20.0, 6.0], [80.0, 5.0], [250.0, -3.0], [1000.0, 0.0], [3000.0, 4.0], [8000.0, -2.0], [20000.0, 1.0]],
            &freqs,
        );
        let bands = fit_curve(&freqs, &target, 48_000.0, 16);
        assert!(bands.len() <= 16);
        let coeffs: Vec<_> = bands.iter().map(|b| biquad::design(b, 48_000.0)).collect();
        let real = coeffs_curve(&coeffs, 48_000.0, &freqs);
        let max_err = real.iter().zip(&target).map(|(a, b)| (a - b).abs()).fold(0.0, f64::max);
        assert!(max_err < 1.0, "error máximo {max_err} dB con {} filtros", bands.len());
    }

    #[test]
    fn flat_curve_needs_no_filters() {
        let freqs = log_freqs(32);
        assert!(fit_curve(&freqs, &vec![0.0; 32], 48_000.0, 16).is_empty());
    }
}
