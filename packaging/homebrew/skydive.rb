# Homebrew cask template, filled at release: the Release workflow sets `version`
# and `sha256` (the SHA-256 of Cloudhop-macOS.dmg as listed in SHA256SUMS) and
# attaches the filled skydive.rb to the release. The zero placeholder below
# never matches a real download, so an unfilled cask fails closed.
cask "skydive" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/{{REPO}}/releases/download/v#{version}/Cloudhop-macOS.dmg",
      verified: "github.com/{{REPO}}/"
  name "Cloudhop"
  desc "Open-source voice and screen agent that clicks and types in your apps"
  homepage "https://github.com/{{REPO}}"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Cloudhop.app"

  zap trash: [
    "~/.config/skydive",
    "~/.skydive",
    "~/Library/Application Support/Skydive",
    "~/Library/Logs/Skydive",
    "~/Library/Preferences/local.skydive.assistant.plist",
  ]

  caveats <<~EOS
    Cloudhop is not notarized yet. The first time you open it, macOS blocks it:
    open System Settings > Privacy & Security and click Open Anyway.
  EOS
end
