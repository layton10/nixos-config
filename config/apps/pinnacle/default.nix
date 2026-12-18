{ config, lib, pkgs-unstable, ... }:
let
  inherit (pkgs-unstable) protobuf;
  # The stock ClientState callback discards the disconnect reason.
  # Log protocol errors, leaving ordinary application exits alone.
  pinnacle = pkgs-unstable.pinnacle.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/state.rs \
        --replace-fail 'fn disconnected(&self, _client_id: ClientId, _reason: DisconnectReason) {}' 'fn disconnected(&self, client: ClientId, reason: DisconnectReason) { if let DisconnectReason::ProtocolError(error) = reason { warn!("Pinnacle Wayland protocol error for {client:?}: {error:?}"); } }'
    '';
  });

  # Bypass the full-screen click catcher only for Pinnacle bar menus.
  # The widget toggle and the menu keyboard handlers remain installed.
  panel = pkgs-unstable.vibepanel.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      widgets=crates/vibepanel/src/widgets
      substituteInPlace "$widgets/layer_shell_popover.rs" \
        --replace-fail 'let catcher = self' 'if std::env::var_os("VIBEPANEL_PINNACLE_NO_CATCHER").is_some() { window.set_keyboard_mode(popover_keyboard_mode()); return; } let catcher = self' \
        --replace-fail 'if CompositorManager::global().backend_name() == "Hyprland" {' 'if std::env::var_os("VIBEPANEL_PINNACLE").is_some() || CompositorManager::global().backend_name() == "Hyprland" {' \
        --replace-fail 'window.set_layer(Layer::Top);' 'window.set_layer(Layer::Overlay);'
      substituteInPlace "$widgets/quick_settings/window.rs" \
        --replace-fail 'window.set_layer(Layer::Top);' 'window.set_layer(Layer::Overlay);'
      substituteInPlace "$widgets/workspaces.rs" \
        --replace-fail '.filter(|ws| display_ids.contains(&ws.id))' '.filter(|ws| ws.name != "parked" && display_ids.contains(&ws.id))'
    '';
  });
  panelLauncher = pkgs-unstable.writeShellScriptBin "pinnacle-vibepanel" ''
    export VIBEPANEL_PINNACLE=1
    export VIBEPANEL_PINNACLE_NO_CATCHER=1
    exec ${panel}/bin/vibepanel "$@"
  '';
  # SDDM starts the compositor through a user service. Restore the login
  # profile paths before Pinnacle starts, so its child processes inherit them.
  session = pkgs-unstable.writeShellScript "pinnacle-login" ''
    nixState="''${XDG_STATE_HOME:-$HOME/.local/state}/nix"
    export PATH="$nixState/profile/bin:$nixState/profiles/home-manager/bin:$HOME/.local/bin:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:''${PATH:-}"
    export XDG_CONFIG_HOME="''${XDG_CONFIG_HOME:-$HOME/.config}"
    configDir="$XDG_CONFIG_HOME/pinnacle"
    if [ -r "$HOME/.config/pinnacle/pinnacle.toml" ]; then
      configDir="$HOME/.config/pinnacle"
    fi
    export PINNACLE_CONFIG_DIR="$configDir"
    export XDG_DATA_DIRS="$nixState/profile/share:$nixState/profiles/home-manager/share:$HOME/.nix-profile/share:/run/current-system/sw/share:/etc/profiles/per-user/$USER/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    echo "Pinnacle session config: $configDir/pinnacle.toml" >&2
    exec ${pinnacle}/bin/pinnacle --session --config-dir "$configDir"
  '';
  # Use the Lua API and protocol files from the same build as the compositor.
  luaConfig = pkgs-unstable.writeShellScriptBin "pinnacle-lua-config" ''
    export XDG_DATA_DIRS="${pinnacle.lua-client-api}/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    export PATH="${protobuf}/bin:$PATH"
    exec ${pinnacle.luaEnv}/bin/lua "$@"
  '';
in
{
  options.apps.pinnacle.enable = lib.mkEnableOption "Pinnacle Wayland session";

  config = lib.mkIf config.apps.pinnacle.enable {
    modules.wallpaper.enable = true;
    environment.systemPackages = [ pinnacle luaConfig panelLauncher protobuf pinnacle.lua-client-api ];
    environment.pathsToLink = [ "/share/pinnacle" ];
    services.displayManager.sessionPackages = [ pinnacle ];

    # The packaged pinnacle.desktop starts pinnacle-session, which calls
    # systemctl --user for these two units. SDDM starts them only on demand.
    systemd.user.services.pinnacle = {
      description = "Pinnacle Wayland compositor";
      bindsTo = [ "graphical-session.target" ];
      wants = [ "graphical-session-pre.target" ];
      after = [ "graphical-session-pre.target" ];
      before = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "notify";
        Slice = "session.slice";
        ExecStart = "${session}";
      };
    };

    systemd.user.targets.pinnacle-shutdown = {
      description = "End the Pinnacle graphical session";
      conflicts = [ "graphical-session.target" "graphical-session-pre.target" ];
      after = [ "graphical-session.target" "graphical-session-pre.target" ];
      unitConfig = {
        DefaultDependencies = false;
        StopWhenUnneeded = true;
      };
    };
  };
}
