//! Pin and hover geometry in observation coordinates.
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct PinRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}
#[repr(C)]
#[derive(Default, Copy, Clone)]
pub struct PinNode {
    pub bounds: PinRect,
    pub hit: PinRect,
    pub reference: u64,
    pub parent: u64,
    pub row: u64,
    pub interactive: bool,
    pub has_hit: bool,
    pub hidden: bool,
}
#[repr(C)]
pub struct PinSelection {
    pub indices: [usize; 3],
    pub count: usize,
    pub gap: f64,
    pub nx: f64,
    pub ny: f64,
}

pub fn pin_hit(horizontal: bool, vertical: bool, hidden: bool) -> bool {
    horizontal && vertical && !hidden
}
pub fn pin_before(tied: bool, smaller: bool, interactive: bool, other: bool) -> bool {
    if tied {
        interactive && !other
    } else {
        smaller
    }
}
pub fn pin_sibling(identical: bool, parent: bool, row: bool) -> bool {
    !identical && (parent || row)
}
#[no_mangle]
pub extern "C" fn faber_pin_finding_v1(
    measured: bool,
    matching: bool,
    muted: bool,
    runtime: bool,
) -> bool {
    runtime && measured && matching && !muted
}
pub fn pin_limit(n: u64) -> u8 {
    n.min(3) as u8
}

impl PinRect {
    fn area(self) -> f64 {
        self.width * self.height
    }
    fn gap(self, other: Self) -> f64 {
        let dx = (other.x - (self.x + self.width))
            .max(self.x - (other.x + other.width))
            .max(0.);
        let dy = (other.y - (self.y + self.height))
            .max(self.y - (other.y + other.height))
            .max(0.);
        dx.hypot(dy)
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct PinTransform {
    pub values: [f64; 6],
}
impl PinTransform {
    fn pixels(self, r: PinRect) -> PinRect {
        let [a, b, c, d, tx, ty] = self.values;
        let u = a * r.width;
        let v = c * r.height;
        let w = b * r.width;
        let h = d * r.height;
        PinRect {
            x: a * r.x + c * r.y + tx + u.min(0.) + v.min(0.),
            y: b * r.x + d * r.y + ty + w.min(0.) + h.min(0.),
            width: u.abs() + v.abs(),
            height: w.abs() + h.abs(),
        }
    }
}

fn select(
    nodes: &[PinNode],
    nx: f64,
    ny: f64,
    width: f64,
    height: f64,
    transform: PinTransform,
) -> PinSelection {
    let mut result = PinSelection {
        indices: [0; 3],
        count: 0,
        gap: -1.,
        nx: nx.clamp(0., 1.),
        ny: ny.clamp(0., 1.),
    };
    let (x, y) = (nx * width, ny * height);
    if !x.is_finite() || !y.is_finite() {
        return result;
    }
    // The half-point tie tolerance isn't a total order. Stable insertion
    // avoids supplying a non-transitive comparator to a sorting routine.
    for (i, node) in nodes.iter().enumerate() {
        let r = transform.pixels(if node.has_hit { node.hit } else { node.bounds });
        if !pin_hit(
            x >= r.x && x <= r.x + r.width,
            y >= r.y && y <= r.y + r.height,
            node.hidden,
        ) {
            continue;
        }
        let area = node.bounds.area();
        let pos = result.indices[..result.count]
            .iter()
            .position(|&j| {
                let other = nodes[j];
                let rhs = other.bounds.area();
                pin_before(
                    (area - rhs).abs() <= 0.5,
                    area < rhs,
                    node.interactive,
                    other.interactive,
                )
            })
            .unwrap_or(result.count);
        if pos < result.indices.len() {
            result.indices[pos..].rotate_right(1);
            result.indices[pos] = i;
            result.count = pin_limit(result.count as u64 + 1) as usize;
        }
    }
    if result.count > 0 {
        let first = nodes[result.indices[0]];
        for node in nodes {
            if pin_sibling(
                node.reference == first.reference,
                first.parent != 0 && first.parent == node.parent,
                first.row != 0 && first.row == node.row,
            ) {
                let gap = first.bounds.gap(node.bounds);
                if result.gap < 0. || result.gap > gap {
                    result.gap = gap;
                }
            }
        }
    }
    result
}

/// # Safety
/// A nonempty input must point to `count` initialized, aligned and readable
/// PinNode records that remain immutable for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn faber_pin_select_v1(
    ptr: *const PinNode,
    count: usize,
    nx: f64,
    ny: f64,
    width: f64,
    height: f64,
    transform: PinTransform,
) -> PinSelection {
    let nodes = if ptr.is_null() || count > isize::MAX as usize / std::mem::size_of::<PinNode>() {
        &[][..]
    } else {
        // SAFETY: borrowed from the caller under the documented array contract.
        unsafe { std::slice::from_raw_parts(ptr, count) }
    };
    select(nodes, nx, ny, width, height, transform)
}

#[cfg(test)]
mod tests {
    use super::*;
    const IDENTITY: PinTransform = PinTransform {
        values: [1., 0., 0., 1., 0., 0.],
    };
    #[test]
    fn hidden_nodes_are_excluded_after_transform() {
        let mut nodes = [node(1, 0., 0., 1.), node(2, 0., 0., 1.)];
        nodes[0].hidden = true;
        let transform = PinTransform {
            values: [0., 2., -2., 0., 6., 2.],
        };
        let selected = select(&nodes, 0.5, 0.3, 10., 10., transform);
        assert_eq!(selected.count, 1);
        assert_eq!(selected.indices[0], 1);
    }
    fn node(reference: u64, x: f64, y: f64, width: f64) -> PinNode {
        PinNode {
            reference,
            bounds: PinRect {
                x,
                y,
                width,
                height: 1.,
            },
            ..Default::default()
        }
    }
    #[test]
    fn hover_uses_hit_box_and_ranks_visual_bounds_stably() {
        let mut nodes = [
            node(1, 0., 0., 9.),
            node(2, 0., 0., 1.),
            node(3, 4., 5., 1.5),
            node(4, 0., 0., 1.),
            node(5, 0., 0., 2.),
        ];
        nodes[2].hit = nodes[1].bounds;
        nodes[2].has_hit = true;
        nodes[2].interactive = true;
        let selection = select(&nodes, 0.5, 0.5, 2., 2., IDENTITY);
        assert_eq!(selection.indices, [2, 1, 3]);
        assert_eq!(selection.count, 3);
        assert_eq!(selection.gap, -1.);
    }
    #[test]
    fn sibling_gap_excludes_same_reference_and_ungrouped_nodes() {
        let mut a = node(1, 0., 0., 1.);
        a.parent = 3;
        let mut b = node(2, 4., 5., 1.);
        b.parent = 3;
        let nodes = [a, a, node(4, 1., 1., 1.), b];
        assert_eq!(select(&nodes, 0., 0., 2., 2., IDENTITY).gap, 5.);
        assert_eq!(select(&nodes, -1., 2., 2., 2., IDENTITY).count, 0);
        assert_eq!(select(&nodes, 0., 0., 2., 2., IDENTITY).indices[0], 0);
    }
}
