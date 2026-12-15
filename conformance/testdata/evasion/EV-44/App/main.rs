mod local_metrics {
    pub const PAD: i32 = 12;
}
fn build_ui(vbox: &gtk4::Box) {
    vbox.set_spacing(local_metrics::PAD);
}
