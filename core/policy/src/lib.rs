//! The host measures pixels and renders messages. Policy sees only normalized measurements.
pub mod host;
pub mod native;
pub mod operations;
pub mod stream;
const LIMITS: [f64; 4] = [0.35, 0.60, 0.02, 2.5];

#[no_mangle]
pub extern "C" fn faber_optical_limit_v1(index: u8) -> f64 {
    LIMITS.get(index as usize).copied().unwrap_or(f64::NAN)
}

/// The four ratios are in [0,1]. Contrast zero means that no background was measured.
/// Return bits 0–5 in input order. Only values strictly beyond the limits warn.
#[no_mangle]
pub extern "C" fn faber_optical_warnings_v1(
    coverage: f64,
    survival: f64,
    android: f64,
    pwa: f64,
    light: f64,
    dark: f64,
) -> u8 {
    let low = |ratio: f64| ratio > 0.0 && ratio < LIMITS[3];
    let flags = [
        coverage < LIMITS[0],
        survival < LIMITS[1],
        android > LIMITS[2],
        pwa > LIMITS[2],
        low(light),
        low(dark),
    ];
    flags
        .into_iter()
        .enumerate()
        .fold(0, |bits, (i, on)| bits | ((on as u8) << i))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_limits_and_adjacent_values() {
        for expected in 0..64u8 {
            let mut args = [0.35f64, 0.60, 0.02, 0.02, 2.5, 2.5];
            for (i, value) in args.iter_mut().enumerate() {
                if expected & (1 << i) != 0 {
                    let bits = value.to_bits();
                    *value = f64::from_bits(if i == 2 || i == 3 { bits + 1 } else { bits - 1 });
                }
            }
            let [a, b, c, d, e, f] = args;
            assert_eq!(faber_optical_warnings_v1(a, b, c, d, e, f), expected);
        }
    }

    #[test]
    fn omitted_backgrounds_do_not_warn() {
        assert_eq!(faber_optical_warnings_v1(1., 1., 0., 0., 0., 0.), 0);
        assert_eq!(faber_optical_warnings_v1(1., 1., 0., 0., 0., 1.), 32);
        assert_eq!(faber_optical_limit_v1(2), 0.02);
        assert!(faber_optical_limit_v1(4).is_nan());
    }
}
pub mod capability;
pub mod contour;
pub mod digest;
pub mod dom;
pub mod guest;
pub mod inspection;
pub mod inventory;
pub mod logs;
pub mod mcp;
pub mod observation;
pub mod portable;
pub mod routes;
pub mod runners;
pub mod smoke;
pub mod spec_registry;
pub mod update;
pub mod workflow;
