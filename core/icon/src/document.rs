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

/// Render instructions for a square canvas with a bottom-left origin.
/// Offsets are measured in the document's canonical 1024-point coordinate system.
#[derive(Default, Clone, Copy, Debug, PartialEq)]
#[repr(C)]
pub struct Draw {
    pub x: f64,
    pub y: f64,
    pub radians: f64,
    pub width: f64,
    pub height: f64,
    pub alpha: f64,
    pub shadow_offset: f64,
    pub shadow_blur: f64,
}

pub fn draw(
    [scale, dx, dy, degrees, opacity]: [f64; 5],
    canvas: u32,
    width: u32,
    height: u32,
) -> Option<Draw> {
    if canvas == 0
        || width == 0
        || height == 0
        || scale <= 0.0
        || opacity <= 0.0
        || !opacity.is_finite()
    {
        return None;
    }
    let side = f64::from(canvas);
    let ratio = side / 1024.;
    let max_edge = f64::from(width.max(height));
    let plan = Draw {
        x: side * 0.5 + dx * ratio,
        y: side * 0.5 - dy * ratio,
        radians: -degrees * std::f64::consts::PI / 180.,
        width: side * scale * (f64::from(width) / max_edge),
        height: side * scale * (f64::from(height) / max_edge),
        alpha: opacity.min(1.0),
        shadow_offset: -8. * ratio,
        shadow_blur: 18. * ratio,
    };
    [plan.x, plan.y, plan.radians, plan.width, plan.height]
        .into_iter()
        .all(f64::is_finite)
        .then_some(plan)
}

#[test]
fn geometry_preserves_aspect_and_converts_ui_coordinates() {
    let t = [0.75, 128., -32., 90., 0.5];
    let p = draw(t, 256, 6, 3).unwrap();
    assert_eq!(
        (p.x, p.y, p.radians, p.width, p.height, p.alpha),
        (160., 136., -std::f64::consts::FRAC_PI_2, 192., 96., 0.5)
    );
    assert_eq!((p.shadow_offset, p.shadow_blur), (-2., 4.5));
    assert_eq!(draw(t, 256, 3, 6).unwrap().width, 96.);
    assert!(draw(t, 0, 6, 3).is_none());
    assert!(draw(t, 256, 0, 3).is_none());
    for i in 0..5 {
        let mut invalid = t;
        invalid[i] = f64::NAN;
        assert!(draw(invalid, 256, 6, 3).is_none());
    }
}

/// A live snapshot excludes hidden layers. A restart snapshot preserves the full document.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Snapshot {
    Live = 1,
    Recovery,
    Busy,
    Conflict,
    Restore,
    Ignore,
}

pub fn save(recovery: bool, exporting: bool, exists: bool) -> Snapshot {
    match (recovery, exporting, exists) {
        (false, _, _) => Snapshot::Live,
        (true, true, _) => Snapshot::Busy,
        (true, false, true) => Snapshot::Conflict,
        _ => Snapshot::Recovery,
    }
}

pub fn restore(same_process: bool, allow_same: bool) -> Snapshot {
    if same_process && !allow_same {
        Snapshot::Ignore
    } else {
        Snapshot::Restore
    }
}

pub fn undo(background_changed: bool, mode_changed: bool) -> bool {
    background_changed || mode_changed
}

#[test]
fn snapshot_preconditions_and_undo() {
    for a in [true, false] {
        for b in [true, false] {
            assert_eq!(save(false, a, b), Snapshot::Live);
            assert_eq!(save(true, a, b) == Snapshot::Recovery, !a && !b);
            assert_eq!(restore(a, b) == Snapshot::Restore, !a || b);
            assert_eq!(undo(a, b), a || b);
        }
    }
    assert_eq!(save(true, true, true), Snapshot::Busy);
    assert_eq!(save(true, false, true), Snapshot::Conflict);
}
