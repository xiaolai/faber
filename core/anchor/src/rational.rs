//! Pure, zero-float rational time arithmetic using `i128` intermediates.
//!
//! Guarantees exactness for musical beats (PPQ/rational fractions) and video
//! timebases (e.g. `30000/1001` fps, Flicks) without IEEE-754 drift.

use core::cmp::Ordering;
use core::fmt;

/// Signed rational time `num / den` with strictly positive denominator (`den > 0`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct RationalTime {
    num: i64,
    den: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RationalError {
    ZeroDenominator,
    Overflow,
    InvalidFormat,
    NegativeValue,
}

fn gcd_u128(mut a: u128, mut b: u128) -> u128 {
    while b != 0 {
        let r = a % b;
        a = b;
        b = r;
    }
    a
}

impl RationalTime {
    /// Construct a reduced rational `num / den`. Fails closed if `den == 0`.
    pub fn new(num: i64, den: u64) -> Result<Self, RationalError> {
        if den == 0 {
            return Err(RationalError::ZeroDenominator);
        }
        if num == 0 {
            return Ok(Self { num: 0, den: 1 });
        }
        let abs_num = (num as i128).unsigned_abs();
        let g = gcd_u128(abs_num, den as u128);
        let r_num = (num as i128) / (g as i128);
        let r_den = (den as u128) / g;
        let num = i64::try_from(r_num).map_err(|_| RationalError::Overflow)?;
        let den = u64::try_from(r_den).map_err(|_| RationalError::Overflow)?;
        Ok(Self { num, den })
    }

    pub const fn num(self) -> i64 {
        self.num
    }

    pub const fn den(self) -> u64 {
        self.den
    }

    pub const fn is_negative(self) -> bool {
        self.num < 0
    }

    /// Exact comparison using `i128` cross-multiplication (no floats, no wrap).
    pub fn cmp_exact(self, other: Self) -> Ordering {
        let lhs = (self.num as i128) * (other.den as i128);
        let rhs = (other.num as i128) * (self.den as i128);
        lhs.cmp(&rhs)
    }

    /// Exact addition using `i128` intermediates, reduced to `i64/u64`.
    pub fn checked_add(self, other: Self) -> Result<Self, RationalError> {
        let g = gcd_u128(self.den as u128, other.den as u128);
        let l_scale = (other.den as u128) / g;
        let r_scale = (self.den as u128) / g;
        let lhs = (self.num as i128)
            .checked_mul(l_scale as i128)
            .ok_or(RationalError::Overflow)?;
        let rhs = (other.num as i128)
            .checked_mul(r_scale as i128)
            .ok_or(RationalError::Overflow)?;
        let num128 = lhs.checked_add(rhs).ok_or(RationalError::Overflow)?;
        let den128 = (self.den as u128)
            .checked_mul(l_scale)
            .ok_or(RationalError::Overflow)?;
        reduce_i128_u128(num128, den128)
    }

    /// Exact subtraction using `i128` intermediates, reduced to `i64/u64`.
    pub fn checked_sub(self, other: Self) -> Result<Self, RationalError> {
        let neg_num = other.num.checked_neg().ok_or(RationalError::Overflow)?;
        self.checked_add(Self {
            num: neg_num,
            den: other.den,
        })
    }

    /// Convert nonnegative rational seconds into exact integer sample index at `sample_rate`,
    /// rounding to nearest sample (half-up) using strictly integer `i128` arithmetic.
    pub fn to_sample_index(self, sample_rate: u64) -> Result<u64, RationalError> {
        if self.num < 0 {
            return Err(RationalError::NegativeValue);
        }
        if sample_rate == 0 {
            return Err(RationalError::ZeroDenominator);
        }
        let num = (self.num as u128)
            .checked_mul(sample_rate as u128)
            .ok_or(RationalError::Overflow)?;
        let den = self.den as u128;
        let half = den / 2;
        let rounded = num
            .checked_add(half)
            .ok_or(RationalError::Overflow)?
            / den;
        u64::try_from(rounded).map_err(|_| RationalError::Overflow)
    }

    /// Convert nonnegative rational seconds to integer frame index under rational `fps`
    /// (`floor(self * fps)`), strictly integer `i128` intermediates.
    pub fn to_frame_index(self, fps: Self) -> Result<u64, RationalError> {
        if self.num < 0 || fps.num <= 0 {
            return Err(RationalError::NegativeValue);
        }
        let num = (self.num as u128)
            .checked_mul(fps.num as u128)
            .ok_or(RationalError::Overflow)?;
        let den = (self.den as u128)
            .checked_mul(fps.den as u128)
            .ok_or(RationalError::Overflow)?;
        if den == 0 {
            return Err(RationalError::ZeroDenominator);
        }
        u64::try_from(num / den).map_err(|_| RationalError::Overflow)
    }

    /// Parse `"num/den"` strictly (no whitespace, no floats, no leading `+`).
    pub fn parse_strict(s: &str) -> Result<Self, RationalError> {
        let (n_str, d_str) = s.split_once('/').ok_or(RationalError::InvalidFormat)?;
        if n_str.is_empty() || d_str.is_empty() || d_str.contains('/') {
            return Err(RationalError::InvalidFormat);
        }
        let n_digits = n_str.strip_prefix('-').unwrap_or(n_str);
        if n_digits.is_empty() || !n_digits.bytes().all(|b| b.is_ascii_digit()) {
            return Err(RationalError::InvalidFormat);
        }
        if !d_str.bytes().all(|b| b.is_ascii_digit()) {
            return Err(RationalError::InvalidFormat);
        }
        let num = n_str
            .parse::<i64>()
            .map_err(|_| RationalError::Overflow)?;
        let den = d_str
            .parse::<u64>()
            .map_err(|_| RationalError::Overflow)?;
        Self::new(num, den)
    }
}

fn reduce_i128_u128(num: i128, den: u128) -> Result<RationalTime, RationalError> {
    if den == 0 {
        return Err(RationalError::ZeroDenominator);
    }
    if num == 0 {
        return Ok(RationalTime { num: 0, den: 1 });
    }
    let g = gcd_u128(num.unsigned_abs(), den);
    let r_num = num / (g as i128);
    let r_den = den / g;
    Ok(RationalTime {
        num: i64::try_from(r_num).map_err(|_| RationalError::Overflow)?,
        den: u64::try_from(r_den).map_err(|_| RationalError::Overflow)?,
    })
}

impl Ord for RationalTime {
    fn cmp(&self, other: &Self) -> Ordering {
        self.cmp_exact(*other)
    }
}

impl PartialOrd for RationalTime {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl fmt::Display for RationalTime {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}/{}", self.num, self.den)
    }
}

/// Zero-allocation exact range hit-test on rational times.
#[inline]
pub fn hit_test_time_range(start: RationalTime, end: RationalTime, query: RationalTime) -> bool {
    start.cmp_exact(query) != Ordering::Greater && query.cmp_exact(end) != Ordering::Greater
}
