//! An ordered layer stack. Payload indices borrow immutable native assets.
//! The proposed insert/replacement payload always occupies slot n.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct Layer {
    pub slot: usize,
    pub hidden: u8,
    pub moving: u8,
}
#[derive(Debug, PartialEq, Eq)]
pub struct Stack {
    pub layers: Vec<Layer>,
    pub selected: Option<usize>,
}

pub enum Change {
    Insert,
    Replace(usize),
    Remove(usize),
    Toggle(usize),
    Move(usize),
    Visible,
}

pub fn edit(input: &[Layer], selected: usize, change: Change) -> Option<Stack> {
    let n = input.len();
    if selected > n
        || input
            .iter()
            .enumerate()
            .any(|(i, v)| v.slot != i || v.hidden > 1 || v.moving > 1)
    {
        return None;
    }
    let mut layers = input.to_vec();
    let mut focus = (selected < n).then_some(selected);
    match change {
        Change::Insert => {
            layers.insert(
                0,
                Layer {
                    slot: n,
                    hidden: 0,
                    moving: 0,
                },
            );
            focus = Some(n)
        }
        Change::Replace(i) => {
            layers.get_mut(i)?.slot = n;
            if focus == Some(i) {
                focus = Some(n)
            }
        }
        Change::Remove(i) => {
            if i >= n {
                return None;
            }
            layers.remove(i);
            if focus == Some(i) {
                focus = layers.first().map(|l| l.slot)
            }
        }
        Change::Toggle(i) => layers.get_mut(i)?.hidden ^= 1,
        Change::Move(gap) => {
            if gap > n {
                return None;
            }
            let at = layers[..gap].iter().filter(|l| l.moving == 0).count();
            let (moved, mut kept): (Vec<_>, Vec<_>) =
                layers.into_iter().partition(|l| l.moving == 1);
            if moved.is_empty() {
                return None;
            }
            kept.splice(at..at, moved);
            layers = kept;
        }
        Change::Visible => layers.retain(|l| l.hidden == 0),
    }
    Some(Stack {
        selected: focus.and_then(|id| layers.iter().position(|l| l.slot == id)),
        layers,
    })
}

/// Background token includes sampled name and mode. An undo is valid only in
/// its original document, even when a new document happens to look identical.
pub fn background(current: u64, expected: u64, changed: bool, texture: bool, asset: bool) -> u8 {
    if current != expected || !changed {
        return 0;
    }
    if texture && asset {
        2
    } else {
        1
    }
}
pub fn tray(scale: f64, alpha: f64, custom: bool, available: bool) -> u8 {
    if !(0.50..=0.96).contains(&scale) || !(0.0..=0.9).contains(&alpha) {
        0
    } else if !custom {
        1
    } else if available {
        2
    } else {
        0
    }
}
pub fn snapshot(mut perform: impl FnMut(u8) -> bool, live: bool) -> bool {
    for effect in [1, 2, 3, if live { 4 } else { 5 }] {
        if !perform(effect) {
            perform(6);
            return false;
        }
    }
    true
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn layer_transaction() {
        let layers = [
            Layer {
                slot: 0,
                hidden: 0,
                moving: 1,
            },
            Layer {
                slot: 1,
                hidden: 1,
                moving: 0,
            },
        ];
        for (change, order, selected) in [
            (Change::Move(2), vec![1, 0], Some(1)),
            (Change::Insert, vec![2, 0, 1], Some(0)),
            (Change::Replace(0), vec![2, 1], Some(0)),
            (Change::Remove(0), vec![1], Some(0)),
            (Change::Visible, vec![0], Some(0)),
        ] {
            let s = edit(&layers, 0, change).unwrap();
            assert_eq!(s.selected, selected);
            assert_eq!(s.layers.iter().map(|v| v.slot).collect::<Vec<_>>(), order);
        }
        assert_eq!(
            edit(&layers, 2, Change::Toggle(0)).unwrap().layers[0].hidden,
            1
        );
        assert_eq!(edit(&layers, 2, Change::Remove(2)), None);
    }
    #[test]
    fn stale_undo_and_invalid_tray() {
        assert_eq!(background(2, 1, true, true, true), 0);
        assert_eq!(background(1, 1, true, true, true), 2);
        assert_eq!(tray(0.8, 0.3, true, false), 0);
        assert_eq!(tray(0.8, 0.3, true, true), 2);
        assert_eq!(tray(f64::NAN, 0.3, false, true), 0);
    }
    #[test]
    fn failure_prevents_publication() {
        for failed in 1..=3 {
            let mut trace = vec![];
            assert!(!snapshot(
                |v| {
                    trace.push(v);
                    v != failed
                },
                true
            ));
            assert_eq!(trace.last(), Some(&6));
            assert!(!trace.contains(&4));
        }
    }
}
