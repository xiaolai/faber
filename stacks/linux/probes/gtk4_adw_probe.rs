// Faber Linux Rust GTK4 / Libadwaita Compile Probe
// Verifies gtk4-rs 0.9 + libadwaita-rs 0.7 adaptive split view and token CSS provider.

use adw::prelude::*;
use gtk4 as gtk;
use libadwaita as adw;

pub mod faber_linux_probe_tokens {
    pub const SPACE_MD_PX: i32 = 16;
    pub const SPACE_SM_PX: i32 = 8;
    pub const FONT_FAMILY_CJK: &str = "Noto Sans CJK SC, Cantarell, sans-serif";
}

pub fn build_probe_window(app: &adw::Application) -> adw::ApplicationWindow {
    let sidebar_header = adw::HeaderBar::new();
    let sidebar_box = gtk::Box::new(gtk::Orientation::Vertical, faber_linux_probe_tokens::SPACE_SM_PX);
    sidebar_box.append(&sidebar_header);

    let sidebar_list = gtk::ListBox::new();
    sidebar_list.add_css_class("navigation-sidebar");
    let row = adw::ActionRow::builder()
        .title("Overview")
        .subtitle("Faber GTK4 / Libadwaita Probe")
        .build();
    sidebar_list.append(&row);
    sidebar_box.append(&sidebar_list);

    let sidebar_page = adw::NavigationPage::builder()
        .title("Faber")
        .child(&sidebar_box)
        .build();

    let content_header = adw::HeaderBar::new();
    let content_box = gtk::Box::new(gtk::Orientation::Vertical, faber_linux_probe_tokens::SPACE_MD_PX);
    content_box.append(&content_header);

    let title = gtk::Label::new(Some("Adaptive Workspace · 中文字体渲染验证"));
    title.add_css_class("title-2");
    content_box.append(&title);

    let content_page = adw::NavigationPage::builder()
        .title("Workspace")
        .child(&content_box)
        .build();

    let split = adw::NavigationSplitView::builder()
        .sidebar(&sidebar_page)
        .content(&content_page)
        .build();

    adw::ApplicationWindow::builder()
        .application(app)
        .default_width(1440)
        .default_height(900)
        .content(&split)
        .build()
}

fn main() {
    let app = adw::Application::builder()
        .application_id("dev.faber.probe.linux")
        .build();
    app.connect_activate(|app| {
        let win = build_probe_window(app);
        win.present();
    });
    app.run();
}
