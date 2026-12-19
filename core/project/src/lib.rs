//! Manifest v1 target rules. Wire identifiers are fixed independently of host enum ordering.
#[no_mangle]
pub extern "C" fn faber_project_posture_v1(platform: u8, posture: u8) -> u8 {
    u8::from(match platform {
        1 | 4 | 5 => posture <= 1,
        2 => matches!(posture, 0 | 2 | 3),
        3 | 6 => posture != 1 && posture <= 6,
        7 => posture <= 3,
        _ => false,
    })
}

#[no_mangle]
pub extern "C" fn faber_project_foldable_v1(platform: u8, posture: u8, flow_foldable: u8) -> u8 {
    u8::from(matches!(platform, 3 | 6) && (matches!(posture, 4..=6) || flow_foldable == 1))
}

#[no_mangle]
pub extern "C" fn faber_project_rank_v1(platform: u8) -> u8 {
    match platform {
        1..=3 | 7 => platform - 1,
        4 | 5 => platform,
        6 => 3,
        _ => u8::MAX,
    }
}

#[no_mangle]
pub extern "C" fn faber_project_kind_v1(platform: u8, posture: u8, profiled: u8) -> u8 {
    match platform {
        5 if profiled == 1 => 2,
        1 | 4 | 5 => 0,
        7 if posture <= 1 => 0,
        2 | 3 | 6 | 7 => 1,
        _ => u8::MAX,
    }
}

#[no_mangle]
pub extern "C" fn faber_project_dimension_v1(kind: u8, height: u8) -> u16 {
    let dimensions = match kind {
        0 => [1440, 900],
        1 => [390, 844],
        2 => [1120, 740],
        _ => return 0,
    };
    dimensions.get(height as usize).copied().unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn legal_posture_bitsets() {
        for (index, expected) in [3, 13, 125, 3, 3, 125, 15].into_iter().enumerate() {
            let mut mask = 0;
            for posture in 0..=6 {
                mask |= faber_project_posture_v1(index as u8 + 1, posture) << posture;
            }
            assert_eq!(mask, expected);
        }
        assert_eq!(faber_project_posture_v1(0, 0), 0);
        assert_eq!(faber_project_posture_v1(6, 7), 0);
    }
    #[test]
    fn foldable_and_defaults() {
        for (rank, platform) in [1, 2, 3, 6, 4, 5, 7].into_iter().enumerate() {
            assert_eq!(faber_project_rank_v1(platform), rank as u8);
            assert_eq!(
                faber_project_foldable_v1(platform, 2, 1),
                u8::from(matches!(platform, 3 | 6))
            );
        }
        assert_eq!(faber_project_kind_v1(5, 0, 1), 2);
        assert_eq!(faber_project_kind_v1(7, 0, 0), 0);
        assert_eq!(faber_project_kind_v1(7, 3, 0), 1);
    }
}

pub mod discovery;
pub mod era;
pub mod live;
pub mod manifest;
pub mod project_document;
pub mod wall;
pub mod adapters;
pub mod yaml;
