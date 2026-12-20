mod desktop;
fn main() {
    for event in 0..=u8::MAX {
        for flags in 0..8 {
            println!("{}", desktop::faber_desktop_v1(event, flags & 4 != 0, flags & 2 != 0, flags & 1 != 0));
        }
    }
}
