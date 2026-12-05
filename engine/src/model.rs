//! Modelo de un perfil de ecualizador. Es el mismo JSON que guarda la app en Swift.
//!
//! Un perfil tiene capas. Cada capa es paramétrica (puntos con tipo, frecuencia,
//! ganancia y Q, como en Luna Player) o dibujada a mano (modo Pen). Las capas se
//! mezclan de abajo hacia arriba con Add, Subtract, Multiply u Over.

use serde::{Deserialize, Serialize};

pub const EQ_MIN_DB: f64 = -20.0;
pub const EQ_MAX_DB: f64 = 20.0;
pub const Q_MIN: f64 = 0.3;
pub const Q_MAX: f64 = 8.0;
pub const FREQ_MIN: f64 = 20.0;
pub const FREQ_MAX: f64 = 20_000.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FilterType {
    Peak,
    LowShelf,
    HighShelf,
    LowPass,
    HighPass,
    BandPass,
    Notch,
}

impl FilterType {
    /// Los tipos que usan ganancia (los demás solo usan frecuencia y Q).
    pub fn uses_gain(self) -> bool {
        matches!(self, FilterType::Peak | FilterType::LowShelf | FilterType::HighShelf)
    }

    pub fn from_index(i: u32) -> FilterType {
        match i {
            1 => FilterType::LowShelf,
            2 => FilterType::HighShelf,
            3 => FilterType::LowPass,
            4 => FilterType::HighPass,
            5 => FilterType::BandPass,
            6 => FilterType::Notch,
            _ => FilterType::Peak,
        }
    }
}

fn yes() -> bool {
    true
}
fn one() -> f64 {
    1.0
}
fn ceiling() -> f64 {
    -1.0
}

/// Un punto del ecualizador.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Band {
    #[serde(rename = "type")]
    pub kind: FilterType,
    pub freq: f64,
    #[serde(default)]
    pub gain: f64,
    #[serde(default = "one")]
    pub q: f64,
    #[serde(default = "yes")]
    pub enabled: bool,
}

impl Band {
    pub fn peak(freq: f64, gain: f64, q: f64) -> Band {
        Band { kind: FilterType::Peak, freq, gain, q, enabled: true }
    }

    /// ¿Cambia el sonido? Una campana o un shelf a 0 dB no hace nada.
    pub fn is_active(&self) -> bool {
        self.enabled && (!self.kind.uses_gain() || self.gain.abs() >= 0.05)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum Blend {
    #[default]
    Add,
    Subtract,
    Multiply,
    Over,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum LayerKind {
    #[default]
    Parametric,
    Pen,
}

/// Una capa: paramétrica (bands) o dibujada (points = [frecuencia Hz, ganancia dB]).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Layer {
    #[serde(default)]
    pub name: String,
    #[serde(default = "yes")]
    pub enabled: bool,
    #[serde(default)]
    pub blend: Blend,
    #[serde(default = "one")]
    pub opacity: f64,
    #[serde(default)]
    pub kind: LayerKind,
    #[serde(default)]
    pub bands: Vec<Band>,
    #[serde(default)]
    pub points: Vec<[f64; 2]>,
}

impl Layer {
    pub fn parametric(bands: Vec<Band>) -> Layer {
        Layer {
            name: String::new(),
            enabled: true,
            blend: Blend::Add,
            opacity: 1.0,
            kind: LayerKind::Parametric,
            bands,
            points: Vec::new(),
        }
    }
}

/// Perfil completo.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Profile {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub preamp_db: f64,
    /// Volumen extra después del EQ (0 a 20 dB). Puede saturar: el limitador lo controla.
    #[serde(default)]
    pub boost_db: f64,
    #[serde(default = "yes")]
    pub limiter: bool,
    #[serde(default = "ceiling")]
    pub limiter_ceiling_db: f64,
    #[serde(default)]
    pub layers: Vec<Layer>,
    /// Capas extra solo para el canal central (5.1 / 7.1). Se suman a las principales.
    #[serde(default)]
    pub center_layers: Vec<Layer>,
    /// Capas extra solo para los canales traseros y laterales (5.1 / 7.1).
    #[serde(default)]
    pub surround_layers: Vec<Layer>,
}

impl Default for Profile {
    fn default() -> Self {
        Profile {
            name: String::new(),
            preamp_db: 0.0,
            boost_db: 0.0,
            limiter: true,
            limiter_ceiling_db: -1.0,
            layers: Vec::new(),
            center_layers: Vec::new(),
            surround_layers: Vec::new(),
        }
    }
}

impl Profile {
    pub fn from_json(text: &str) -> Result<Profile, serde_json::Error> {
        serde_json::from_str(text)
    }
}
