mod desktop;
fn main() {
    for event in 0..=u8::MAX {
        for flags in 0..8 {
            println!("{}", desktop::faber_desktop_v1(event, flags & 4 != 0, flags & 2 != 0, flags & 1 != 0));
        }
    }
    for bare in [false, true] {
        for flags in 0..8 {
            println!("{}", desktop::faber_auto_inspect_v1(flags & 4 != 0, flags & 2 != 0, flags & 1 != 0, bare) as u8);
        }
    }
}
