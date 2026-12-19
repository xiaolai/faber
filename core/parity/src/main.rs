use faber_parity::*;
use std::io::{self, BufRead};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).collect::<Vec<_>>() != ["--json"] {
        return Err("use --json with history prior_clipped clipped missing control same_tag metric delta_bits on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let row = line?
            .split_whitespace()
            .map(str::parse::<u64>)
            .collect::<Result<Vec<_>, _>>()?;
        let [history, prior, clipped, missing, control, same, metric, bits] =
            row.get(..8).unwrap_or_default()[..]
        else {
            return Err("expected eight integers".into());
        };
        let delta = f64::from_bits(bits);
        if row[..6].iter().any(|&flag| flag > 1) || delta.is_sign_negative() || delta.is_nan() {
            return Err("invalid flag or unsigned delta".into());
        }
        let decision = faber_parity_hint_v1(
            history == 1,
            prior == 1,
            clipped == 1,
            missing == 1,
            control == 1,
            same == 1,
        );
        let result = match metric {
            0 => faber_parity_geometry_v1(delta),
            1 => faber_parity_style_v1(delta),
            2 => faber_parity_scroll_v1(delta),
            _ => return Err("invalid metric".into()),
        };
        if row.len() == 8 {
            println!("[{decision},{}]", result as u8);
            continue;
        }
        if !matches!(row.len(), 30 | 32)
            || row[8] > 5
            || row[12] > 2
            || row[17] > 5
            || row
                .iter()
                .enumerate()
                .take(30)
                .skip(8)
                .any(|(i, &v)| !matches!(i, 8 | 12 | 17) && v > 1)
        {
            return Err("invalid lifecycle facts".into());
        }
        let web = faber_parity_web_v1(
            row[8] as u8,
            row[9] != 0,
            row[10] != 0,
            row[11] != 0,
            row[12] as u8,
            row[13] != 0,
        );
        let cell = faber_parity_cell_v1(row[14] != 0, row[15] != 0, row[16] != 0);
        let column = faber_parity_column_v1(
            row[17] as u8,
            row[18] != 0,
            row[19] != 0,
            row[20] != 0,
            row[21] != 0,
            row[22] != 0,
            row[23] != 0,
        );
        let refresh = faber_parity_refresh_v1(
            row[24] != 0,
            row[25] != 0,
            row[26] != 0,
            row[27] != 0,
            row[28] != 0,
            row[29] != 0,
        );
        let frame = faber_parity_frame_v1(
            history == 1,
            prior == 1,
            clipped == 1,
            missing == 1,
            control == 1,
        ) as u8;
        let a = row[17] as u8;
        let [x, y, z, w, v] = [18, 19, 20, 21, 22].map(|i| row[i] != 0);
        let capacity = faber_parity_capacity_v1(a.into(), x, y, z, w);
        let route = faber_parity_route_v1(a, x, y, z);
        let publish = faber_parity_publish_v1(x, y, z, w);
        let intent = faber_parity_intent_v1(a, x, y, z, w, v);
        let fence = faber_parity_fence_v1(x, y, z, w) as u8;
        let effect = faber_parity_effect_v1(a + 6 * row[23] as u8, x, y, z, w, v);
        let suffix = if let [cmd, key] = &row[30..] {
            let field = request::faber_parity_field_v1((*cmd).try_into()?, (*key).try_into()?);
            let navigation = request::faber_parity_navigation_v1(
                history != 0,
                prior != 0,
                clipped != 0,
                missing != 0,
            );
            let address = request::faber_parity_address_v1(
                if history == 1 { 4096 } else { 4097 },
                prior != 0,
                clipped != 0,
                missing != 0,
                control != 0,
                same != 0,
            ) as u8;
            use observations::*;
            let [a, b, c, d, e, f] =
                [history, prior, clipped, missing, control, same].map(|v| v != 0);
            let available = availability(a, b, c, d, e) as u8;
            let mark = faber_parity_mark_v1(a, b, c, d, e, if f { 127 } else { 128 });
            let peer = faber_parity_peer_v1(a, b, c, d as usize);
            let surface = sample(a, b, c, d, e, f) as u8;
            let group = faber_parity_group_v1(a, b, c, d, 1 + e as usize, f);
            let changed = style_change(a, b, c) as u8;
            let lane = faber_parity_lane_v1((*cmd).try_into()?);
            let lifecycle = faber_parity_lifecycle_v1(a, b);
            let resize = faber_parity_resize_v1(a, b, c) as u8;
            let difference = faber_parity_difference_v1(a, b) as u8;
            let source = faber_parity_frame_source_v1(a, b, c, d, e);
            format!(",{field},{navigation},{address},{available},{mark},{peer},{surface},{group},{changed},{lane},{lifecycle},{resize},{difference},{source}")
        } else {
            String::new()
        };
        println!(
            "[{decision},{},{web},{cell},{column},{refresh},{frame},{capacity},{route},{publish},{intent},{fence},{effect}{suffix}]",
            result as u8
        );
    }
    Ok(())
}
