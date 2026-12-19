//! SHA-256 for registry artifact interoperability (FIPS 180-4).
use std::num::Wrapping as W;
const K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];
const INITIAL: [u32; 8] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

fn compress(state: &mut [u32; 8], block: &[u8]) {
    let mut w = [W(0u32); 64];
    for (out, bytes) in w.iter_mut().zip(block.as_chunks::<4>().0) {
        *out = W(u32::from_be_bytes(*bytes));
    }
    for i in 16..64 {
        let x = w[i - 15].0;
        let y = w[i - 2].0;
        let s0 = x.rotate_right(7) ^ x.rotate_right(18) ^ (x >> 3);
        let s1 = y.rotate_right(17) ^ y.rotate_right(19) ^ (y >> 10);
        w[i] = w[i - 16] + W(s0) + w[i - 7] + W(s1);
    }
    let mut v = state.map(W);
    for (word, k) in w.into_iter().zip(K) {
        let [a, b, c, d, e, f, g, h] = v;
        let s1 = e.0.rotate_right(6) ^ e.0.rotate_right(11) ^ e.0.rotate_right(25);
        let s0 = a.0.rotate_right(2) ^ a.0.rotate_right(13) ^ a.0.rotate_right(22);
        let t1 = h + W(s1) + ((e & f) ^ (!e & g)) + W(k) + word;
        let t2 = W(s0) + ((a & b) ^ (a & c) ^ (b & c));
        v = [t1 + t2, a, b, c, d + t1, e, f, g];
    }
    for (out, value) in state.iter_mut().zip(v) {
        *out = out.wrapping_add(value.0);
    }
}

pub fn sha256(data: &[u8]) -> [u8; 32] {
    let mut state = INITIAL;
    let (blocks, rem) = data.as_chunks::<64>();
    for block in blocks {
        compress(&mut state, block);
    }
    let mut last = [0; 128];
    last[..rem.len()].copy_from_slice(rem);
    last[rem.len()] = 0x80;
    let end = if rem.len() < 56 { 64 } else { 128 };
    last[end - 8..end].copy_from_slice(&(data.len() as u64).wrapping_mul(8).to_be_bytes());
    for block in last[..end].as_chunks::<64>().0 {
        compress(&mut state, block);
    }
    let mut result = [0; 32];
    for (bytes, value) in result.as_chunks_mut::<4>().0.iter_mut().zip(state) {
        bytes.copy_from_slice(&value.to_be_bytes());
    }
    result
}
pub fn buffers(empty: bool, input: bool, output: bool, sized: bool) -> bool {
    (empty || input) && output && sized
}

/// # Safety
/// Non-null input must be readable for len bytes and output writable for capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_registry_sha256_v1(
    input: *const u8,
    len: usize,
    out: *mut u8,
    capacity: usize,
) -> bool {
    if !buffers(
        len == 0,
        !input.is_null(),
        !out.is_null(),
        capacity >= 32 && len <= isize::MAX as usize,
    ) {
        return false;
    }
    let data = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(input, len) }
    };
    let digest = sha256(data);
    unsafe { out.copy_from_nonoverlapping(digest.as_ptr(), digest.len()) };
    true
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn registry_vectors() {
        for (len, hex) in [
            (
                0,
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            ),
            (
                55,
                "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318",
            ),
            (
                56,
                "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a",
            ),
            (
                63,
                "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34",
            ),
            (
                64,
                "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb",
            ),
            (
                65,
                "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0",
            ),
            (
                1000000,
                "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0",
            ),
        ] {
            let digest = sha256(&vec![b'a'; len]);
            assert_eq!(
                digest
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect::<String>(),
                hex
            );
        }
    }
}
