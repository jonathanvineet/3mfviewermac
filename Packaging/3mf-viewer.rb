# Template: release.sh fills in the version and checksum and writes dist/3mf-viewer.rb.
cask "3mf-viewer" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/@REPO@/releases/download/v#{version}/3MF-Viewer-#{version}.zip"
  name "3MF Viewer"
  desc "Quick Look preview and Finder thumbnails for 3MF 3D printing files"
  homepage "https://github.com/@REPO@"

  depends_on macos: :monterey

  app "3MF Viewer.app"

  # Not notarized: clear the download quarantine so Gatekeeper lets the Quick Look
  # extensions load, then register them so Space works without opening the app first.
  # (A plain postflight block, not postflight_steps: pluginkit can't reach its daemon
  # from inside the install-steps sandbox.)
  postflight do
    app_path = "#{appdir}/3MF Viewer.app"
    system_command "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", app_path], must_succeed: false
    lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/" \
                 "LaunchServices.framework/Support/lsregister"
    system_command lsregister, args: ["-f", "-R", app_path], must_succeed: false
    %w[ThreeMFPreview ThreeMFThumbnail].each do |ext|
      system_command "/usr/bin/pluginkit",
                     args:         ["-a", "#{app_path}/Contents/PlugIns/#{ext}.appex"],
                     must_succeed: false
    end
    system_command "/usr/bin/qlmanage", args: ["-r"], must_succeed: false, print_stderr: false
  end

  uninstall quit: "com.elco.ThreeMFViewer"

  zap trash: [
    "~/Library/Containers/com.elco.ThreeMFViewer",
    "~/Library/Containers/com.elco.ThreeMFViewer.Preview",
    "~/Library/Containers/com.elco.ThreeMFViewer.Thumbnail",
  ]

  caveats <<~EOS
    Select any .3mf file in Finder and press Space to preview it in 3D.
    If nothing shows, turn on "3MF Viewer" in System Settings → General →
    Login Items & Extensions → Quick Look, then relaunch Finder.
  EOS
end
