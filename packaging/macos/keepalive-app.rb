# scripts/release.sh fills in the version and the checksum and pushes this file
# to stigoleg/homebrew-tap.
cask "keepalive-app" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/stigoleg/keep-alive/releases/download/v#{version}/KeepAlive_#{version}_darwin_universal.zip"
  name "KeepAlive"
  desc "Menu bar app that keeps the computer awake and Teams/Slack Active"
  homepage "https://github.com/stigoleg/keep-alive"

  livecheck do
    skip "Auto-generated on release."
  end

  depends_on macos: ">= :sonoma"

  app "KeepAlive.app"

  uninstall quit: "io.github.stigoleg.keepalive.app"

  zap trash: "~/Library/Preferences/io.github.stigoleg.keepalive.app.plist"

  caveats <<~EOS
    KeepAlive is in the menu bar; it has no Dock icon.
    Simulating activity needs Accessibility and Input Monitoring:
    System Settings > Privacy & Security.
    If you installed the login service from the app, remove it there before
    you uninstall the app.
  EOS
end
