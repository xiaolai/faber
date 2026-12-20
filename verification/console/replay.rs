// Compiled alongside an exact copy of the product module or one named mutation.
mod console;
use console::{
    console_region, faber_console_region_v1 as region, faber_console_transition_v1 as step,
};

fn main() {
    for op in 0..=u8::MAX {
        for bits in 0..16 {
            print!(
                "{}",
                step(
                    op,
                    bits & 8 != 0,
                    bits & 4 != 0,
                    bits & 2 != 0,
                    bits & 1 != 0
                )
            );
        }
    }
    println!();
    for size in [0, 1, 4096, 4097, u64::MAX] {
        for bits in 0..8 {
            print!(
                "{}",
                u8::from(console_region(
                    bits & 4 != 0,
                    bits & 2 != 0,
                    bits & 1 != 0,
                    size
                ))
            );
        }
    }
    println!();
    // Concrete representatives of the abstract region predicates.
    for (x, y, w, h, size) in [
        (0., 0., 0., 0., 1),
        (1., 1., 0., 0., 1),
        (0.5, 0.5, 0.5, 0.5, 1),
        (0.5, 0.5, 0., 0.5, 1),
        (0.5, 0.5, 0.5, 0., 1),
        (0.6, 0.5, 0.5, 0.5, 1),
        (0.5, 0.6, 0.5, 0.5, 1),
        (f64::NAN, 0., 0., 0., 1),
        (0., f64::INFINITY, 0., 0., 1),
        (-0.1, 0., 0., 0., 1),
        (0., -0.1, 0., 0., 1),
        (1., 0., f64::MIN_POSITIVE, 0.1, 1),
        (0., 1., 0.1, f64::MIN_POSITIVE, 1),
        (0., 0., 0., 0., 0),
        (0., 0., 1., 1., 4096),
        (0., 0., 1., 1., 4097),
        (-0.1, 0., 0.5, 0.5, 1),
        (0., -0.1, 0.5, 0.5, 1),
        (0.5, 0.5, -0.1, 0.5, 1),
        (0.5, 0.5, 0.5, -0.1, 1),
        (f64::MIN_POSITIVE, 0., 1., 0.1, 1),
        (0., f64::MIN_POSITIVE, 0.1, 1., 1),
        (0., 0., f64::NAN, 0.5, 1),
        (0., 0., 0.5, f64::INFINITY, 1),
    ] {
        print!("{}", u8::from(region(x, y, w, h, size)));
    }
    println!();
}
