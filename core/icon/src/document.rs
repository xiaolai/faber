//! Document selection and export workflow. Inputs are stable platform codes.
pub fn deletion(n: u64, selected: u64, removed: u64) -> u64 {
    if removed >= n || selected > n {
        return n;
    }
    if removed == selected {
        0
    } else {
        selected - u64::from(selected > removed)
    }
}

pub fn publish(car_required: bool, car_failed: bool, failed: bool) -> bool {
    !failed && !(car_required && car_failed)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Effect {
    Icon = 1,
    Car,
    AppSet,
    Legacy,
    Menu,
    Previews,
    Source,
    TraySource,
    Android,
    Windows,
    Linux,
    Harmony,
    Web,
    Publish,
}

/// Stage Apple first. Preserve requested cross-platform order and prepare
/// the raster stack once. The publish effect is always last.
pub fn plan(platforms: &[u8], previews: bool) -> Option<Vec<Effect>> {
    use Effect::*;
    let mut steps = Vec::new();
    let mut cross = Vec::new();
    let mut tray = false;
    for &platform in platforms {
        match platform {
            1 => {
                if steps.is_empty() {
                    steps.extend([Icon, Car, AppSet, Legacy, Menu]);
                    if previews {
                        steps.push(Previews);
                    }
                }
            }
            2..=6 => {
                let op = [Android, Windows, Linux, Harmony, Web][usize::from(platform - 2)];
                tray |= matches!(op, Windows | Linux);
                if !cross.contains(&op) {
                    cross.push(op);
                }
            }
            _ => return None,
        }
    }
    if !cross.is_empty() {
        steps.push(if tray { TraySource } else { Source });
        steps.extend(cross);
    }
    steps.push(Publish);
    Some(steps)
}

/// Calibrated Studio transform, independent of renderer and canvas dimensions.
pub const RESET: [f64; 5] = [0.74, 0., 0., 0., 1.];

pub fn issues([scale, x, y, rotation, opacity]: [f64; 5]) -> u8 {
    u8::from(!(0.0..=1.5).contains(&scale))
        | (u8::from(!(0.0..=1.0).contains(&opacity)) << 1)
        | (u8::from(![x, y, rotation].into_iter().all(f64::is_finite)) << 2)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn finite_transform_bounds() {
        assert_eq!(issues(RESET), 0);
        assert_eq!(issues([1.5, -512., 512., -360., 0.]), 0);
        assert_eq!(issues([f64::NAN, 0., f64::INFINITY, 0., -1.]), 7);
        assert_eq!(issues([0., 0., 0., f64::NAN, 1.]), 4);
    }

    #[test]
    fn every_target_subset_and_appearance_option() {
        for mask in 0u8..64 {
            for previews in [false, true] {
                let ids: Vec<_> = (1..=6).filter(|id| mask & (1 << (id - 1)) != 0).collect();
                let steps = plan(&ids, previews).unwrap();
                assert_eq!(steps.last(), Some(&Effect::Publish));
                assert_eq!(steps.contains(&Effect::Car), mask & 1 != 0);
                assert_eq!(steps.contains(&Effect::Previews), previews && mask & 1 != 0);
                assert_eq!(steps.contains(&Effect::TraySource), mask & 12 != 0);
                assert_eq!(
                    steps.contains(&Effect::Source),
                    mask & 62 != 0 && mask & 12 == 0
                );
                assert_eq!(
                    steps
                        .iter()
                        .filter(|e| (9..=13).contains(&(**e as u8)))
                        .count(),
                    (mask & 62).count_ones() as usize
                );
                assert_eq!(
                    plan(&[ids.as_slice(), ids.as_slice()].concat(), previews).unwrap(),
                    steps
                );
            }
        }
        assert_eq!(plan(&[7], false), None);
        assert_eq!(
            plan(&[6, 2], false).unwrap(),
            [
                Effect::Source,
                Effect::Web,
                Effect::Android,
                Effect::Publish
            ]
        );
    }

    #[test]
    fn selection_always_tracks_the_surviving_identity() {
        for n in 1..32 {
            for selected in 0..=n {
                for removed in 0..n {
                    let remaining: Vec<_> = (0..n).filter(|x| *x != removed).collect();
                    let expected = if selected == removed {
                        0
                    } else {
                        remaining
                            .iter()
                            .position(|x| *x == selected)
                            .unwrap_or(remaining.len())
                    };
                    assert_eq!(deletion(n, selected, removed), expected as u64);
                }
            }
        }
        assert_eq!(deletion(u64::MAX, u64::MAX, 0), u64::MAX - 1);
        assert_eq!(deletion(2, 3, 1), 2);
        assert_eq!(deletion(2, 0, 2), 2);
    }
}
