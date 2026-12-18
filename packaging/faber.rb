cask "faber" do
  version "0.3.4"
  sha256 :no_check # Replace with release tarball/DMG SHA-256 on tagged GitHub Release

  url "https://github.com/xiaolai/faber/releases/download/v#{version}/Faber-#{version}-arm64.dmg",
      verified: "github.com/xiaolai/faber/"
  name "Faber"
  desc "Universal all-platform icon studio, UI spike compiler, and multi-OS live verifier"
  homepage "https://github.com/xiaolai/faber"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"
  depends_on arch: :arm64

  app "Faber.app"
  binary "#{appdir}/Faber.app/Contents/Helpers/faber", target: "faber"
  binary "#{appdir}/Faber.app/Contents/Helpers/faberd", target: "faberd"

  uninstall launchctl: "com.lixiaolai.faber.daemon",
            quit:      "com.lixiaolai.faber.macOS"

  zap trash: [
    "~/Library/Application Support/com.lixiaolai.faber.macOS",
    "~/Library/Caches/com.lixiaolai.faber.macOS",
    "~/Library/Preferences/com.lixiaolai.faber.macOS.plist",
    "~/Library/Saved Application State/com.lixiaolai.faber.macOS.savedState",
  ]
end
