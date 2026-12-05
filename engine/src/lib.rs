//! luna_dsp: motor de audio de Luna EQ para Mac.
//!
//! Biquads RBJ (la misma matemática de Luna Player), capas con mezcla, ajuste de
//! curvas dibujadas a biquads, preamp, volumen extra, limitador suave y hasta 8
//! canales. Sin latencia añadida y seguro para el hilo de tiempo real.

pub mod autoeq;
pub mod biquad;
pub mod curve;
pub mod engine;
pub mod ffi;
pub mod fit;
pub mod model;

pub use engine::Engine;
pub use model::{Band, Blend, FilterType, Layer, LayerKind, Profile};
