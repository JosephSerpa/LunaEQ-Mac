//! Motor de tiempo real.
//!
//! - El hilo de control (UI, perfiles) arma una `Chain` nueva y la publica con un
//!   puntero atómico. El hilo de audio nunca espera, nunca reserva memoria y nunca
//!   libera memoria.
//! - Las cadenas viejas se liberan en el hilo de control cuando el hilo de audio ya
//!   terminó el bloque que podía estar usándolas (contador `epoch`).
//! - Preamp, volumen extra y bypass cambian con una rampa de 5 ms para no hacer clics.
//! - Todo son biquads: cero latencia añadida por el motor.

use crate::biquad::{self, Coeffs, State};
use crate::curve;
use crate::model::Profile;
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicU32, AtomicU64, Ordering::SeqCst};
use std::sync::Mutex;

pub const MAX_FILTERS: usize = 64;
pub const MAX_CHANNELS: usize = 8;
pub const GROUP_MAIN: u8 = 0;
pub const GROUP_CENTER: u8 = 1;
pub const GROUP_SURROUND: u8 = 2;
const GROUPS: usize = 3;
const CHUNK: usize = 64;
/// Frecuencia del tono para mantener despiertos audífonos Bluetooth: tan grave que no se oye
/// a niveles bajos, pero suficiente para que el audífono no crea que hay silencio.
pub const KEEPALIVE_HZ: f64 = 25.0;

#[derive(Clone)]
struct Group {
    coeffs: [Coeffs; MAX_FILTERS],
    n: usize,
}

impl Group {
    fn from(list: &[Coeffs]) -> Group {
        let mut g = Group { coeffs: [Coeffs::IDENTITY; MAX_FILTERS], n: list.len().min(MAX_FILTERS) };
        g.coeffs[..g.n].copy_from_slice(&list[..g.n]);
        g
    }
}

/// Todo lo que el hilo de audio necesita, ya calculado.
struct Chain {
    id: u64,
    groups: [Group; GROUPS],
    channel_group: [u8; MAX_CHANNELS],
    preamp: f32,
    boost: f32,
    limiter: bool,
    ceiling: f32,
    smooth: f32,
    /// Avance de fase por muestra del tono de "mantener despierto" (25 Hz).
    keepalive_step: f64,
}

struct RtState {
    z: [[State; MAX_FILTERS]; MAX_CHANNELS],
    n: [usize; MAX_CHANNELS],
    chain_id: u64,
    wet: f32,
    preamp: f32,
    boost: f32,
    keepalive_phase: f64,
}

struct Control {
    profile: Profile,
    sample_rate: f64,
    channel_group: [u8; MAX_CHANNELS],
    next_id: u64,
    retired: Vec<(u64, *mut Chain)>,
}

pub struct Engine {
    current: AtomicPtr<Chain>,
    epoch: AtomicU64,
    in_process: AtomicBool,
    bypass: AtomicBool,
    /// Amplitud lineal del tono de "mantener despierto" (bits de f32); 0 = apagado.
    keepalive: AtomicU32,
    peak_bits: AtomicU32,
    rt: UnsafeCell<RtState>,
    control: Mutex<Control>,
}

// El estado de tiempo real (`rt`) solo lo toca el hilo de audio: un solo hilo llama a `process`.
unsafe impl Sync for Engine {}
unsafe impl Send for Engine {}

fn db_to_lin(db: f64) -> f32 {
    10f64.powf(db / 20.0) as f32
}

/// Canales por grupo según el número de canales (orden estándar de Core Audio:
/// L R C LFE Ls Rs [Lrs Rrs]).
pub fn default_groups(channels: usize) -> [u8; MAX_CHANNELS] {
    let mut g = [GROUP_MAIN; MAX_CHANNELS];
    if channels >= 6 {
        g[2] = GROUP_CENTER;
        for c in g.iter_mut().take(channels.min(MAX_CHANNELS)).skip(4) {
            *c = GROUP_SURROUND;
        }
    }
    g
}

impl Engine {
    pub fn new(sample_rate: f64) -> Engine {
        let control = Control {
            profile: Profile::default(),
            sample_rate,
            channel_group: [GROUP_MAIN; MAX_CHANNELS],
            next_id: 1,
            retired: Vec::new(),
        };
        let chain = Box::into_raw(Box::new(Self::build(&control, 0)));
        Engine {
            current: AtomicPtr::new(chain),
            epoch: AtomicU64::new(0),
            in_process: AtomicBool::new(false),
            bypass: AtomicBool::new(false),
            keepalive: AtomicU32::new(0),
            peak_bits: AtomicU32::new(0),
            rt: UnsafeCell::new(RtState {
                z: [[State::default(); MAX_FILTERS]; MAX_CHANNELS],
                n: [0; MAX_CHANNELS],
                chain_id: 0,
                wet: 1.0,
                preamp: 1.0,
                boost: 1.0,
                keepalive_phase: 0.0,
            }),
            control: Mutex::new(control),
        }
    }

    fn build(c: &Control, id: u64) -> Chain {
        let p = &c.profile;
        let fs = c.sample_rate;
        let main = curve::resolve(&p.layers, fs);
        let with_extra = |extra: &[crate::model::Layer]| -> Vec<Coeffs> {
            if extra.iter().all(|l| !l.enabled) {
                return main.clone();
            }
            let mut v = main.clone();
            v.extend(curve::resolve(extra, fs));
            v
        };
        let center = with_extra(&p.center_layers);
        let surround = with_extra(&p.surround_layers);
        Chain {
            id,
            groups: [Group::from(&main), Group::from(&center), Group::from(&surround)],
            channel_group: c.channel_group,
            preamp: db_to_lin(p.preamp_db.clamp(-20.0, 20.0)),
            boost: db_to_lin(p.boost_db.clamp(0.0, 20.0)),
            limiter: p.limiter,
            ceiling: db_to_lin(p.limiter_ceiling_db.clamp(-12.0, 0.0)),
            smooth: (1.0 - (-1.0 / (0.005 * fs)).exp()) as f32,
            keepalive_step: 2.0 * std::f64::consts::PI * KEEPALIVE_HZ / fs,
        }
    }

    fn publish(&self, c: &mut Control) {
        let id = c.next_id;
        c.next_id += 1;
        let fresh = Box::into_raw(Box::new(Self::build(c, id)));
        let old = self.current.swap(fresh, SeqCst);
        let e = self.epoch.load(SeqCst);
        if self.in_process.load(SeqCst) {
            c.retired.push((e, old));
        } else {
            // El hilo de audio no está en un bloque: el próximo ya lee la cadena nueva.
            drop(unsafe { Box::from_raw(old) });
        }
        self.collect(c);
    }

    fn collect(&self, c: &mut Control) {
        let now = self.epoch.load(SeqCst);
        c.retired.retain(|&(e, ptr)| {
            if now > e {
                drop(unsafe { Box::from_raw(ptr) });
                false
            } else {
                true
            }
        });
    }

    pub fn collect_garbage(&self) {
        let mut c = self.control.lock().unwrap();
        self.collect(&mut c);
    }

    pub fn set_profile(&self, profile: Profile) {
        let mut c = self.control.lock().unwrap();
        c.profile = profile;
        self.publish(&mut c);
    }

    pub fn set_sample_rate(&self, sample_rate: f64) {
        if !(8_000.0..=768_000.0).contains(&sample_rate) {
            return;
        }
        let mut c = self.control.lock().unwrap();
        c.sample_rate = sample_rate;
        self.publish(&mut c);
    }

    pub fn set_channel_groups(&self, groups: &[u8]) {
        let mut c = self.control.lock().unwrap();
        let mut g = [GROUP_MAIN; MAX_CHANNELS];
        for (dst, src) in g.iter_mut().zip(groups) {
            *dst = (*src).min(GROUP_SURROUND);
        }
        c.channel_group = g;
        self.publish(&mut c);
    }

    /// Tono inaudible que evita que algunos audífonos Bluetooth se "duerman" en partes
    /// muy bajas o en silencio (y corten el inicio de lo que viene). `db` <= -120 lo apaga.
    pub fn set_keepalive_db(&self, db: f32) {
        let amp = if db <= -120.0 { 0.0 } else { 10f32.powf(db.clamp(-80.0, -30.0) / 20.0) };
        self.keepalive.store(amp.to_bits(), SeqCst);
    }

    pub fn set_bypass(&self, on: bool) {
        self.bypass.store(on, SeqCst);
    }

    /// Pico de salida desde la última lectura, en dB (−120 si hubo silencio).
    pub fn take_peak_db(&self) -> f32 {
        let p = f32::from_bits(self.peak_bits.swap(0, SeqCst));
        if p <= 1e-6 {
            -120.0
        } else {
            20.0 * p.log10()
        }
    }

    /// Respuesta real (con los biquads que suenan) del grupo principal, preamp incluido.
    pub fn realized_curve(&self, freqs: &[f64]) -> Vec<f64> {
        let c = self.control.lock().unwrap();
        let coeffs = curve::resolve(&c.profile.layers, c.sample_rate);
        let pre = c.profile.preamp_db;
        curve::coeffs_curve(&coeffs, c.sample_rate, freqs).into_iter().map(|v| v + pre).collect()
    }

    /// Procesa en el lugar. `channels[i]` tiene al menos `frames` muestras.
    /// Tiempo real: sin locks, sin reservar ni liberar memoria.
    pub fn process(&self, channels: &mut [&mut [f32]], frames: usize) {
        self.in_process.store(true, SeqCst);
        let chain = unsafe { &*self.current.load(SeqCst) };
        let rt = unsafe { &mut *self.rt.get() };
        let nch = channels.len().min(MAX_CHANNELS);

        if chain.id != rt.chain_id {
            for ch in 0..nch {
                let n = chain.groups[chain.channel_group[ch] as usize].n;
                for s in rt.z[ch].iter_mut().take(n).skip(rt.n[ch]) {
                    *s = State::default();
                }
                rt.n[ch] = n;
            }
            rt.chain_id = chain.id;
        }

        let target_wet = if self.bypass.load(SeqCst) { 0.0 } else { 1.0 };
        let mut wet = [0f32; CHUNK];
        let mut pre = [0f32; CHUNK];
        let mut boost = [0f32; CHUNK];
        let mut ka = [0f32; CHUNK];
        let keep_amp = f32::from_bits(self.keepalive.load(SeqCst));
        let mut peak = 0f32;
        let k = chain.smooth;
        let c = chain.ceiling;
        let knee = c * 0.8;

        let mut start = 0;
        while start < frames {
            let len = CHUNK.min(frames - start);
            for i in 0..len {
                ka[i] = if keep_amp > 0.0 {
                    rt.keepalive_phase += chain.keepalive_step;
                    if rt.keepalive_phase > std::f64::consts::TAU { rt.keepalive_phase -= std::f64::consts::TAU; }
                    keep_amp * rt.keepalive_phase.sin() as f32
                } else {
                    0.0
                };
                rt.wet += (target_wet - rt.wet) * k;
                rt.preamp += (chain.preamp - rt.preamp) * k;
                rt.boost += (chain.boost - rt.boost) * k;
                wet[i] = rt.wet;
                pre[i] = rt.preamp;
                boost[i] = rt.boost;
            }
            for (ch, buf) in channels.iter_mut().enumerate().take(nch) {
                let g = &chain.groups[chain.channel_group[ch] as usize];
                let z = &mut rt.z[ch];
                for i in 0..len {
                    let dry = buf[start + i];
                    let mut y = (dry * pre[i]) as f64;
                    for f in 0..g.n {
                        y = biquad::tick(&g.coeffs[f], &mut z[f], y);
                    }
                    let mut y = y as f32 * boost[i];
                    if chain.limiter {
                        let a = y.abs();
                        if a > knee {
                            y = y.signum() * (knee + (c - knee) * ((a - knee) / (c - knee)).tanh());
                        }
                    } else {
                        y = y.clamp(-1.0, 1.0);
                    }
                    let out = dry + (y - dry) * wet[i] + ka[i];
                    peak = peak.max(out.abs());
                    buf[start + i] = out;
                }
            }
            start += len;
        }

        // Evita números subnormales en los filtros cuando hay silencio.
        for ch in 0..nch {
            for s in rt.z[ch].iter_mut().take(rt.n[ch]) {
                if s.z1.abs() < 1e-25 {
                    s.z1 = 0.0;
                }
                if s.z2.abs() < 1e-25 {
                    s.z2 = 0.0;
                }
            }
        }
        if peak.is_finite() {
            self.peak_bits.fetch_max(peak.to_bits(), SeqCst);
        }
        self.epoch.fetch_add(1, SeqCst);
        self.in_process.store(false, SeqCst);
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        let c = self.control.get_mut().unwrap();
        for (_, ptr) in c.retired.drain(..) {
            drop(unsafe { Box::from_raw(ptr) });
        }
        drop(unsafe { Box::from_raw(*self.current.get_mut()) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Band, Layer};

    fn sine(freq: f32, fs: f32, n: usize, amp: f32) -> Vec<f32> {
        (0..n).map(|i| amp * (2.0 * std::f32::consts::PI * freq * i as f32 / fs).sin()).collect()
    }

    fn rms(x: &[f32]) -> f32 {
        (x.iter().map(|v| v * v).sum::<f32>() / x.len() as f32).sqrt()
    }

    #[test]
    fn flat_profile_is_transparent() {
        let e = Engine::new(48_000.0);
        let mut l = sine(1000.0, 48_000.0, 4800, 0.5);
        let orig = l.clone();
        e.process(&mut [&mut l[..]], 4800);
        for (a, b) in l.iter().zip(&orig) {
            assert!((a - b).abs() < 1e-6);
        }
    }

    #[test]
    fn peak_boost_changes_level_by_its_gain() {
        let e = Engine::new(48_000.0);
        let mut p = Profile::default();
        p.limiter = false;
        p.layers = vec![Layer::parametric(vec![Band::peak(1000.0, 6.0, 1.0)])];
        e.set_profile(p);
        let mut x = sine(1000.0, 48_000.0, 48_000, 0.1);
        let before = rms(&x[24_000..]);
        e.process(&mut [&mut x[..]], 48_000);
        let gain_db = 20.0 * (rms(&x[24_000..]) / before).log10();
        assert!((gain_db - 6.0).abs() < 0.1, "{gain_db}");
    }

    #[test]
    fn bypass_ramps_back_to_dry() {
        let e = Engine::new(48_000.0);
        let mut p = Profile::default();
        p.layers = vec![Layer::parametric(vec![Band::peak(1000.0, -12.0, 1.0)])];
        e.set_profile(p);
        e.set_bypass(true);
        let mut x = sine(1000.0, 48_000.0, 9600, 0.3);
        let orig = x.clone();
        e.process(&mut [&mut x[..]], 9600);
        // Tras 100 ms la rampa de 5 ms ya terminó: suena igual que la entrada.
        assert!((rms(&x[4800..]) - rms(&orig[4800..])).abs() < 1e-3);
    }

    #[test]
    fn limiter_keeps_peaks_under_ceiling() {
        let e = Engine::new(48_000.0);
        let mut p = Profile::default();
        p.preamp_db = 12.0;
        e.set_profile(p);
        let mut x = sine(100.0, 48_000.0, 4800, 0.9);
        e.process(&mut [&mut x[..]], 4800);
        let ceiling = 10f32.powf(-1.0 / 20.0);
        assert!(x.iter().all(|v| v.abs() <= ceiling + 1e-4));
        assert!(e.take_peak_db() <= -0.99);
    }

    #[test]
    fn surround_layers_only_touch_rear_channels() {
        let e = Engine::new(48_000.0);
        e.set_channel_groups(&default_groups(6));
        let mut p = Profile::default();
        p.limiter = false;
        p.surround_layers = vec![Layer::parametric(vec![Band::peak(1000.0, -10.0, 1.0)])];
        e.set_profile(p);
        let mut bufs: Vec<Vec<f32>> = (0..6).map(|_| sine(1000.0, 48_000.0, 9600, 0.2)).collect();
        let orig = rms(&bufs[0][4800..]);
        {
            let mut refs: Vec<&mut [f32]> = bufs.iter_mut().map(|b| &mut b[..]).collect();
            e.process(&mut refs, 9600);
        }
        assert!((rms(&bufs[0][4800..]) - orig).abs() < 1e-4, "frontal intacto");
        let rear_db = 20.0 * (rms(&bufs[4][4800..]) / orig).log10();
        assert!((rear_db + 10.0).abs() < 0.2, "trasero {rear_db}");
    }

    #[test]
    fn keepalive_adds_a_quiet_25hz_tone_only_when_on() {
        let e = Engine::new(48_000.0);
        let mut silent = vec![0f32; 48_000];
        e.process(&mut [&mut silent[..]], 48_000);
        assert!(silent.iter().all(|v| *v == 0.0), "apagado: el silencio sigue siendo silencio");
        e.set_keepalive_db(-50.0);
        let mut x = vec![0f32; 48_000];
        e.process(&mut [&mut x[..]], 48_000);
        let peak_db = 20.0 * x.iter().fold(0f32, |m, v| m.max(v.abs())).log10();
        assert!((peak_db + 50.0).abs() < 0.2, "pico {peak_db} dB");
        // 25 Hz: 25 ciclos por segundo = 50 cruces por cero.
        let crossings = x.windows(2).filter(|w| w[0] <= 0.0 && w[1] > 0.0).count();
        assert!((24..=26).contains(&crossings), "{crossings} ciclos");
        e.set_keepalive_db(-200.0);
        let mut y = vec![0f32; 4800];
        e.process(&mut [&mut y[..]], 4800);
        assert!(y.iter().all(|v| *v == 0.0));
    }

    #[test]
    fn swapping_profiles_while_processing_is_safe() {
        let e = std::sync::Arc::new(Engine::new(48_000.0));
        let audio = {
            let e = e.clone();
            std::thread::spawn(move || {
                let mut l = vec![0.1f32; 256];
                let mut r = vec![0.1f32; 256];
                for _ in 0..4000 {
                    e.process(&mut [&mut l[..], &mut r[..]], 256);
                }
            })
        };
        for i in 0..500 {
            let mut p = Profile::default();
            p.layers = vec![Layer::parametric(vec![Band::peak(100.0 + i as f64, 3.0, 1.0)])];
            e.set_profile(p);
        }
        audio.join().unwrap();
        e.collect_garbage();
    }
}
