use faber_resources::*;
use std::io::{self, BufRead};

fn main() -> Result<(), &'static str> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json");
    }
    for row in io::stdin().lock().lines() {
        let line = row.map_err(|_| "read error")?;
        let mut fields = line.split_whitespace();
        let mut values = [0u64; 17];
        for n in &mut values {
            *n = fields
                .next()
                .ok_or("short row")?
                .parse()
                .map_err(|_| "invalid integer")?;
        }
        let [p, h, a, s, r, q, l, d, f, n, b, u, w, i, t, j, v] = values;
        if fields.next().is_some() || p > 2 || d > 2 || h | b | u | w > 1 {
            return Err("invalid row");
        }
        let admit = faber_admission_v1(p as u8, h as u8, a, s, r, q, l, d as u8, f, n);
        let eligible = faber_evictable_v1(p as u8, b as u8, u as u8, w as u8);
        let before = faber_evict_before_v1(p as u8, i, t, j, v);
        println!("[{admit},{eligible},{before}]");
    }
    Ok(())
}
