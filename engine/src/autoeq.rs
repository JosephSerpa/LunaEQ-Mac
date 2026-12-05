//! Lee archivos ParametricEQ.txt de AutoEq (formato de Equalizer APO):
//!
//! ```text
//! Preamp: -6.2 dB
//! Filter 1: ON LSC Fc 105 Hz Gain 5.6 dB Q 0.70
//! Filter 2: ON PK Fc 2000 Hz Gain -2.1 dB Q 1.41
//! ```

use crate::model::{Band, FilterType, Layer};
use serde::Serialize;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoEqImport {
    pub preamp_db: f64,
    pub layer: Layer,
}

fn number_after(tokens: &[&str], key: &str) -> Option<f64> {
    let i = tokens.iter().position(|t| t.eq_ignore_ascii_case(key))?;
    tokens.get(i + 1)?.replace(',', ".").parse().ok()
}

pub fn parse(text: &str, name: &str) -> Result<AutoEqImport, String> {
    let mut preamp = 0.0;
    let mut bands = Vec::new();
    for raw in text.lines() {
        let line = raw.trim();
        if let Some(rest) = line.strip_prefix("Preamp:") {
            preamp = rest
                .trim()
                .trim_end_matches("dB")
                .trim()
                .replace(',', ".")
                .parse()
                .map_err(|_| format!("Preamp no válido: {line}"))?;
            continue;
        }
        if !line.starts_with("Filter") {
            continue;
        }
        let tokens: Vec<&str> = line.split_whitespace().collect();
        if !tokens.iter().any(|t| *t == "ON") {
            continue;
        }
        let Some(kind_pos) = tokens.iter().position(|t| *t == "ON").map(|p| p + 1) else { continue };
        let kind = match tokens.get(kind_pos).copied().unwrap_or("") {
            "PK" | "PEQ" | "Modal" => FilterType::Peak,
            "LS" | "LSC" | "LSQ" => FilterType::LowShelf,
            "HS" | "HSC" | "HSQ" => FilterType::HighShelf,
            "LP" | "LPQ" => FilterType::LowPass,
            "HP" | "HPQ" => FilterType::HighPass,
            "BP" => FilterType::BandPass,
            "NO" => FilterType::Notch,
            _ => continue,
        };
        let freq = number_after(&tokens, "Fc").ok_or_else(|| format!("Falta Fc: {line}"))?;
        let gain = number_after(&tokens, "Gain").unwrap_or(0.0);
        let q = number_after(&tokens, "Q").unwrap_or(if kind.uses_gain() && kind != FilterType::Peak { 0.71 } else { 1.0 });
        bands.push(Band { kind, freq, gain, q, enabled: true });
    }
    if bands.is_empty() {
        return Err("No se encontraron filtros".into());
    }
    let mut layer = Layer::parametric(bands);
    layer.name = name.to_string();
    Ok(AutoEqImport { preamp_db: preamp, layer })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_autoeq_file() {
        let text = "Preamp: -6.2 dB\nFilter 1: ON LSC Fc 105 Hz Gain 5.6 dB Q 0.70\nFilter 2: ON PK Fc 2000 Hz Gain -2.1 dB Q 1.41\nFilter 3: OFF PK Fc 3000 Hz Gain 1 dB Q 1\n";
        let r = parse(text, "HD 600").unwrap();
        assert_eq!(r.preamp_db, -6.2);
        assert_eq!(r.layer.bands.len(), 2);
        assert_eq!(r.layer.bands[0].kind, FilterType::LowShelf);
        assert_eq!(r.layer.bands[1].gain, -2.1);
    }
}
