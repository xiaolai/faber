//! Compare premultiplied RGBA8 canvases. The caller owns all buffers.
#![forbid(unsafe_code)]

#[derive(Debug, PartialEq, Eq, Copy, Clone)]
#[repr(u8)]
pub enum Class {
    Unchanged,
    Changed,
    Masked,
}

pub fn classify(delta: u8, tolerance: u8, masked: bool) -> Class {
    if masked {
        Class::Masked
    } else if delta > tolerance {
        Class::Changed
    } else {
        Class::Unchanged
    }
}

#[derive(Debug, PartialEq, Eq, Copy, Clone)]
#[repr(u8)]
pub enum Coverage {
    Accepted,
    Empty,
    Sparse,
}

pub fn coverage(evaluated: u64, total: u64, allow_sparse: bool) -> Coverage {
    if evaluated == 0 {
        Coverage::Empty
    } else if !allow_sparse && evaluated < total.div_ceil(10) {
        Coverage::Sparse
    } else {
        Coverage::Accepted
    }
}

#[derive(Debug, Copy, Clone)]
pub struct Metrics {
    pub evaluated: usize,
    pub changed: usize,
    pub ssim: Option<f64>,
}

#[derive(Default, Clone, Copy)]
struct Channel {
    a: f64,
    b: f64,
    aa: f64,
    bb: f64,
    ab: f64,
}
impl Channel {
    fn add(&mut self, a: f64, b: f64) {
        self.a += a;
        self.b += b;
        self.aa += a * a;
        self.bb += b * b;
        self.ab += a * b;
    }
    fn score(self, inv: f64) -> f64 {
        let a = self.a * inv;
        let b = self.b * inv;
        let va = (self.aa * inv - a * a).max(0.);
        let vb = (self.bb * inv - b * b).max(0.);
        let cov = self.ab * inv - a * b;
        let num = (2. * a * b + 6.5025) * (2. * cov + 58.5225);
        let den = (a * a + b * b + 6.5025) * (va + vb + 58.5225);
        (num / den).clamp(0., 1.)
    }
}

pub struct Canvases<'a> {
    pub width: usize,
    pub height: usize,
    pub before: &'a [u8],
    pub after: &'a [u8],
    /// Empty or exactly one byte per pixel, nonzero for ignored pixels.
    pub mask: &'a [u8],
}
impl Canvases<'_> {
    fn masked(&self, i: usize) -> bool {
        !self.mask.is_empty() && self.mask[i] != 0
    }
    fn similarity(&self) -> Option<f64> {
        let size = 8.min(self.width).min(self.height);
        let stride = match self.width.max(self.height) {
            512.. => 4,
            128.. => 2,
            _ => 1,
        };
        let mut sum = 0.;
        let mut windows = 0usize;
        for y in (0..=self.height - size).step_by(stride) {
            for x in (0..=self.width - size).step_by(stride) {
                let mut channels = [Channel::default(); 3];
                let mut n = 0;
                for row in y..y + size {
                    let start = row * self.width + x;
                    for i in start..start + size {
                        if self.masked(i) {
                            continue;
                        }
                        for (c, stats) in channels.iter_mut().enumerate() {
                            stats.add(self.before[4 * i + c] as f64, self.after[4 * i + c] as f64);
                        }
                        n += 1;
                    }
                }
                if n > 0 {
                    let inv = 1. / n as f64;
                    sum += channels.iter().map(|s| s.score(inv)).sum::<f64>() / 3.;
                    windows += 1;
                }
            }
        }
        (windows > 0).then(|| (sum / windows as f64).clamp(0., 1.))
    }

    /// None means invalid dimensions or buffer lengths. A fully masked
    /// measurement is valid but has no score, distinct from a score of zero.
    pub fn compare(&self, tolerance: u8, mut heatmap: Option<&mut [u8]>) -> Option<Metrics> {
        let pixels = self.width.checked_mul(self.height)?;
        let bytes = pixels.checked_mul(4)?;
        if pixels == 0
            || self.before.len() != bytes
            || self.after.len() != bytes
            || (!self.mask.is_empty() && self.mask.len() != pixels)
            || heatmap.as_ref().is_some_and(|v| v.len() != bytes)
        {
            return None;
        }
        let mut evaluated = 0;
        let mut changed = 0;
        for (i, (a, b)) in self
            .before
            .as_chunks::<4>()
            .0
            .iter()
            .zip(self.after.as_chunks::<4>().0.iter())
            .enumerate()
        {
            let delta = (0..4).map(|c| a[c].abs_diff(b[c])).max().unwrap_or(0);
            let class = classify(delta, tolerance, self.masked(i));
            evaluated += usize::from(class != Class::Masked);
            changed += usize::from(class == Class::Changed);
            if let Some(output) = heatmap.as_mut() {
                let rgba = match class {
                    Class::Masked => [48, 62, 84, 255],
                    Class::Changed => {
                        let complement = 1. - (delta as f64 / 255.).max(0.45);
                        [
                            255,
                            (complement * 70.) as u8,
                            (85. + complement * 60.) as u8,
                            255,
                        ]
                    }
                    Class::Unchanged => {
                        let luma =
                            (0.299 * b[0] as f64 + 0.587 * b[1] as f64 + 0.114 * b[2] as f64)
                                .trunc();
                        let dim = (luma * 0.28) as u8 + 14;
                        [dim, dim, dim, 255]
                    }
                };
                output[4 * i..4 * i + 4].copy_from_slice(&rgba);
            }
        }
        Some(Metrics {
            evaluated,
            changed,
            ssim: self.similarity(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn masks_and_tolerance() {
        let mut out = [0; 12];
        let pair = Canvases {
            width: 3,
            height: 1,
            before: &[0; 12],
            after: &[0, 0, 0, 2, 0, 0, 0, 255, 255, 0, 0, 0],
            mask: &[0, 0, 1],
        };
        let m = pair.compare(2, Some(&mut out)).unwrap();
        assert_eq!((m.evaluated, m.changed, m.ssim), (2, 1, Some(1.)));
        assert_eq!(out, [14, 14, 14, 255, 255, 0, 85, 255, 48, 62, 84, 255]);
        assert_eq!(
            Canvases {
                mask: &[1; 3],
                ..pair
            }
            .compare(2, None)
            .unwrap()
            .ssim,
            None
        );
    }
    #[test]
    fn shape_errors_are_atomic() {
        let mut out = [3; 4];
        let pair = Canvases {
            width: 1,
            height: 1,
            before: &[0; 4],
            after: &[0; 4],
            mask: &[],
        };
        assert!(Canvases {
            width: usize::MAX,
            ..pair
        }
        .compare(0, Some(&mut out))
        .is_none());
        assert!(Canvases {
            mask: &[1, 1],
            ..pair
        }
        .compare(0, Some(&mut out))
        .is_none());
        assert!(pair.compare(0, Some(&mut out[..3])).is_none());
        assert_eq!(out, [3; 4]);
    }
    #[test]
    fn coverage_boundaries() {
        assert_eq!(coverage(0, 1, true), Coverage::Empty);
        assert_eq!(coverage(1, 10, false), Coverage::Accepted);
        assert_eq!(coverage(1, 11, false), Coverage::Sparse);
        assert_eq!(coverage(1, u64::MAX, true), Coverage::Accepted);
    }
    #[test]
    fn similarity_is_symmetric() {
        for w in [1, 8, 128, 513] {
            let a: Vec<u8> = (0..w * 4 * 9).map(|i| (i * 13) as u8).collect();
            let b: Vec<u8> = a.iter().map(|x| x.saturating_add(35)).collect();
            let pair = Canvases {
                width: w,
                height: 9,
                before: &a,
                after: &b,
                mask: &[],
            };
            let m = pair.compare(0, None).unwrap();
            let rev = Canvases {
                before: &b,
                after: &a,
                ..pair
            }
            .compare(0, None)
            .unwrap();
            assert_eq!(m.ssim, rev.ssim);
            assert!((0.0..1.0).contains(&m.ssim.unwrap()));
        }
    }
}
pub mod visual_policy;

/// Shared pure premultiplied RGBA8 pixel-diff utility (`faber-pixel-util`),
/// reused cleanly by UI-Craft, Icon Studio, and Video blades without leaking
/// into `faber-kernel-bridge`.
pub mod pixel_util {
    pub use crate::{classify, coverage, Canvases, Class, Coverage, Metrics};
}
