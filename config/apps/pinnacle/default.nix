{ config, lib, pkgs-unstable, ... }:
let
  inherit (pkgs-unstable) pinnacle protobuf;
  # SDDM starts the compositor through a user service. Restore the login
  # profile paths before Pinnacle starts, so its child processes inherit them.
  session = pkgs-unstable.writeShellScript "pinnacle-login" ''
    export PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:''${PATH:-}"
    export XDG_CONFIG_HOME="''${XDG_CONFIG_HOME:-$HOME/.config}"
    configDir="$XDG_CONFIG_HOME/pinnacle"
    if [ -r "$HOME/.config/pinnacle/pinnacle.toml" ]; then
      configDir="$HOME/.config/pinnacle"
    fi
    export PINNACLE_CONFIG_DIR="$configDir"
    export XDG_DATA_DIRS="/run/current-system/sw/share:/etc/profiles/per-user/$USER/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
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
    environment.systemPackages = [ pinnacle luaConfig protobuf pinnacle.lua-client-api ];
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
