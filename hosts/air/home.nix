{pkgs, ...}: let
  # Second account (same home as chatgpt-2)
  codex2 = pkgs.writeShellApplication {
    name = "codex2";
    text = ''CODEX_HOME=$HOME/.codex-2 exec /opt/homebrew/bin/codex "$@"'';
  };

  # Second ChatGPT instance on the codex2 account
  chatgpt2 = pkgs.writeShellApplication {
    name = "chatgpt-2";
    text = ''
      data="$HOME/Library/Application Support/ChatGPT-2"
      exec /usr/bin/open -n -a /Applications/ChatGPT.app \
        --env CODEX_HOME="$HOME/.codex-2" --env CODEX_ELECTRON_USER_DATA_PATH="$data" \
        --args --user-data-dir="$data"
    '';
  };

  # "ChatGPT 2" in Spotlight
  chatgpt2App = pkgs.runCommand "chatgpt-2-app" {} ''
    app="$out/Applications/ChatGPT 2.app/Contents"
    mkdir -p "$app/MacOS"
    cp ${chatgpt2}/bin/chatgpt-2 "$app/MacOS/"
    cat > "$app/Info.plist" <<EOF
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>CFBundleExecutable</key><string>chatgpt-2</string>
      <key>CFBundleIdentifier</key><string>local.chatgpt-2</string>
      <key>CFBundleName</key><string>ChatGPT 2</string>
      <key>CFBundlePackageType</key><string>APPL</string>
      <key>LSUIElement</key><true/>
    </dict>
    </plist>
    EOF
  '';
in {
  imports = [
    ../../home/common.nix
    ./cache-maintenance.nix
    ./default-apps.nix
  ];

  home.stateVersion = "25.05";

  # Real copies in ~/Applications so Spotlight finds them
  targets.darwin.linkApps.enable = false;
  targets.darwin.copyApps.enable = true;

  home.packages = with pkgs; [
    python314
    duti
    codex2
    chatgpt2
    chatgpt2App
  ];
}
