//! Medición rápida: costo del motor por segundo de audio y tiempo del ajuste Pen.
use luna_dsp::{curve, fit, Band, Engine, Layer, Profile};
use std::time::Instant;

fn main() {
    let fs = 48_000.0;
    let e = Engine::new(fs);
    let mut p = Profile::default();
    p.layers = vec![Layer::parametric((0..8).map(|i| Band::peak(60.0 * 2f64.powi(i), 3.0, 1.0)).collect())];
    e.set_profile(p);
    let mut l = vec![0.1f32; 256];
    let mut r = vec![0.1f32; 256];
    let blocks = 48_000 * 60 / 256; // 60 s de audio
    let t = Instant::now();
    for _ in 0..blocks {
        e.process(&mut [&mut l[..], &mut r[..]], 256);
    }
    let secs = t.elapsed().as_secs_f64();
    println!("8 filtros, estéreo, 48 kHz: {:.3} ms por segundo de audio ({:.3}% de un núcleo)", secs / 60.0 * 1000.0, secs / 60.0 * 100.0);

    let freqs = curve::log_freqs(curve::FIT_POINTS);
    let target = curve::pen_curve(&[[20.0, 6.0], [80.0, 5.0], [250.0, -3.0], [1000.0, 0.0], [3000.0, 4.0], [8000.0, -2.0], [20000.0, 1.0]], &freqs);
    let t = Instant::now();
    let bands = fit::fit_curve(&freqs, &target, fs, 16);
    println!("Ajuste Pen: {} filtros en {:.1} ms", bands.len(), t.elapsed().as_secs_f64() * 1000.0);
}
