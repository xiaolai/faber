import FaberRust

extension FaberManifest {
    /// Minimal valid blank scaffold compiled into the shared core.
    package static let blankScaffold = try! FaberManifest.parse(yaml: String(cString: faber_project_starter_v1()))

    #if DEBUG
    /// Test-only multi-platform fixture (compiled strictly out of release builds).
    package static let starter = try! FaberManifest.parse(yaml: """
        version: 1
        project:
          id: fixture
          name: Fixture App
        targets:
          webDesktop:
            platform: web
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.faber.fixture"
            posture: desktop
            viewport: [1280, 800]
          windowsMain:
            platform: windows
            app: "FixtureApp.exe"
            posture: desktop
            viewport: [1280, 800]
          linuxMain:
            platform: linux
            app: "fixture-app"
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            app: "com.faber.fixture.ios"
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            app: "com.faber.fixture.android"
            posture: unfolded
            viewport: [841, 701]
          harmonyPhone:
            platform: harmony
            app: "com.faber.fixture.harmony"
            posture: phone
            viewport: [390, 844]
        fixtures:
          typical:
            webDesktop: { ready: "inbox-list" }
            macosMain: { ready: "inbox-list" }
            androidFold: { ready: "inbox-list" }
        routes:
          inbox:
            title: "Inbox Workspace"
            webDesktop: { open: "/inbox", ready: "inbox-list" }
            macosMain: { open: "fixture://inbox" }
            windowsMain: { open: "fixture://inbox" }
            linuxMain: { open: "fixture://inbox" }
            webPhone: { open: "/inbox" }
            iosMain: { open: "fixture://inbox" }
            androidFold: { open: "fixture://inbox" }
            harmonyPhone: { open: "fixture://inbox" }
          settings:
            title: "Preferences"
            webDesktop: { open: "/settings" }
            macosMain: { open: "fixture://settings" }
            iosMain: { open: "fixture://settings" }
            androidFold: { open: "fixture://settings" }
        matrix:
          webDesktopTypicalLight:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: light
            contrast: normal
            locale: en-US
            textScale: 1.0
          webDesktopTypicalDark:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: dark
            contrast: normal
            locale: en-US
            textScale: 1.0
        """)
    #endif
}
