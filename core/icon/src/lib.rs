//! Decisions for an icon document. The caller supplies normalized metadata and layer ranks.
pub mod apple_slots;
pub mod artwork;
pub mod bundle;
pub mod comparison;
pub mod compositor;
pub mod document;
pub mod document_host;
pub mod edit;
pub mod export;
pub mod fixture;
pub mod host_input;
pub mod icon_audit;
pub mod icon_discovery;
pub mod loader;
pub mod live_reload;
pub use live_reload::*;
pub mod icon_manifest;
pub mod material;
pub mod optical_rules;
pub use optical_rules::{faber_optical_limit_v1, faber_optical_warnings_v1};
pub mod optics;
pub mod project_checks;
pub mod publication;
pub mod rendition;
pub mod reopen;
pub mod session;
pub mod studio;
pub mod svg;
pub mod texture;
pub mod tray;
pub mod workspace;
pub mod workspace_sm;
pub use workspace_sm::*;
pub const MAX_CANVAS: u64 = 4096;

#[no_mangle]
pub extern "C" fn faber_icon_canvas_max_v1() -> u64 {
    MAX_CANVAS
}

/// Three metadata flags and a canvas flag. Negative host integers normalize to zero.
#[no_mangle]
pub extern "C" fn faber_icon_issues_v1(
    schema: u64,
    name_present: u8,
    targets: u64,
    canvas: u64,
) -> u8 {
    u8::from(schema == 0)
        | (u8::from(name_present != 1) << 1)
        | (u8::from(targets == 0) << 2)
        | (u8::from(!(1..=MAX_CANVAS).contains(&canvas)) << 3)
}

/// 0 default, 1 transparent, 2 plated. Platform IDs are in FaberIcon.h.
#[no_mangle]
pub extern "C" fn faber_icon_plate_v1(platform: u8, style: u8) -> u8 {
    u8::from(style == 2 || (style == 0 && matches!(platform, 1 | 2 | 5)))
}

/// Original destination is a gap in 0..=count. Removing selected items before
/// that gap moves it left. Rank is zero-based within the item's own partition.
/// Returns count on inconsistent input. No caller buffers are borrowed.
#[no_mangle]
pub extern "C" fn faber_icon_rank_v1(
    count: u64,
    selected: u64,
    destination: u64,
    before: u64,
    moving: u8,
    rank: u64,
) -> u64 {
    if selected > count || destination > count || before > destination || before > selected {
        return count;
    }
    let gap = destination - before;
    let kept = count - selected;
    if gap > kept {
        return count;
    }
    match moving {
        1 if rank < selected => gap + rank,
        0 if rank < kept && rank < gap => rank,
        0 if rank < kept => rank + selected,
        _ => count,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn metadata_and_plates() {
        assert_eq!(faber_icon_issues_v1(0, 0, 0, 4097), 15);
        assert_eq!(faber_icon_issues_v1(2, 1, 1, 4096), 0);
        for p in 1..=6 {
            assert_eq!(
                faber_icon_plate_v1(p, 0),
                [1, 1, 0, 0, 1, 0][p as usize - 1]
            );
            assert_eq!(faber_icon_plate_v1(p, 1), 0);
            assert_eq!(faber_icon_plate_v1(p, 2), 1);
        }
    }
    #[test]
    fn invalid_and_largest_inputs() {
        let m = u64::MAX;
        assert_eq!(faber_icon_rank_v1(m, m, m, m, 1, m - 1), m - 1);
        assert_eq!(faber_icon_rank_v1(m, 1, m, 1, 1, 0), m - 1);
        assert_eq!(faber_icon_rank_v1(4, 5, 2, 2, 1, 0), 4);
        assert_eq!(faber_icon_rank_v1(4, 2, 5, 1, 1, 0), 4);
        assert_eq!(faber_icon_rank_v1(4, 2, 4, 1, 1, 0), 4);
        assert_eq!(faber_icon_rank_v1(4, 2, 0, 1, 1, 0), 4);
    }
    #[test]
    fn all_moves_through_nine_layers_are_stable_permutations() {
        for n in 1..=9u64 {
            for mask in 0..(1u64 << n) {
                let moves = |i: &u64| mask & (1 << i) != 0;
                let moving: Vec<_> = (0..n).filter(moves).collect();
                for to in 0..=n {
                    let before = (0..to).filter(moves).count();
                    let expected: Vec<_> = (0..to)
                        .filter(|i| !moves(i))
                        .chain(moving.iter().copied())
                        .chain((to..n).filter(|i| !moves(i)))
                        .collect();
                    let mut actual = vec![n; n as usize];
                    let mut ranks = [0; 2];
                    for i in 0..n {
                        let lane = moves(&i) as usize;
                        let pos = faber_icon_rank_v1(
                            n,
                            moving.len() as u64,
                            to,
                            before as u64,
                            lane as u8,
                            ranks[lane],
                        );
                        actual[pos as usize] = i;
                        ranks[lane] += 1;
                    }
                    assert_eq!(actual, expected);
                }
            }
        }
    }
}
