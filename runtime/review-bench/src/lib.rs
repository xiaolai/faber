//! Real-target replay helpers, deterministic PRNG (`SplitMix64`), and seeded torture corpus generator.

pub mod corpus;
pub mod replay;

/// Deterministic 64-bit PRNG (SplitMix64) — zero external dependencies.
#[derive(Clone, Copy, Debug)]
pub struct Rng {
    state: u64,
}

impl Rng {
    pub const fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    #[inline]
    pub fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    #[inline]
    pub fn range(&mut self, bound: u64) -> u64 {
        if bound == 0 {
            0
        } else {
            self.next_u64() % bound
        }
    }

    #[inline]
    pub fn coin(&mut self) -> bool {
        (self.next_u64() & 1) == 1
    }
}
