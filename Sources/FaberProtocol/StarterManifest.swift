extension FaberManifest {
    /// The built-in sample is shared by headless consumers and native clients.
    package static let starter: FaberManifest = {
        let starterYAML = """
        version: 1
        project:
          id: starter
          name: Faber Starter
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.example.starter"
            posture: desktop
            viewport: [1280, 800]
          windowsMain:
            platform: windows
            app: "Starter.exe"
            posture: desktop
            viewport: [1280, 800]
          linuxMain:
            platform: linux
            app: "starter"
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            app: "com.example.starter.ios"
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            app: "com.example.starter.android"
            posture: unfolded
            viewport: [841, 701]
          harmonyPhone:
            platform: harmony
            app: "com.example.starter.harmony"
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
            macosMain: { open: "starter://inbox" }
            windowsMain: { open: "starter://inbox" }
            linuxMain: { open: "starter://inbox" }
            webPhone: { open: "/inbox" }
            iosMain: { open: "starter://inbox" }
            androidFold: { open: "starter://inbox" }
            harmonyPhone: { open: "starter://inbox" }
          settings:
            title: "Preferences"
            webDesktop: { open: "/settings" }
            macosMain: { open: "starter://settings" }
            iosMain: { open: "starter://settings" }
            androidFold: { open: "starter://settings" }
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
        """
        return try! FaberManifest.parse(yaml: starterYAML)
    }()
}
