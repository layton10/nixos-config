{ config, lib, pkgs, pkgs-stable, ... }:
let
  steam = "${config.programs.steam.package}/bin/steam";
  packagedKodi = pkgs.kodi.withPackages (addons: [
    # Kodi already includes the generic gamepad. Only add the TV remote layout.
    addons.joystick
    addons.inputstream-adaptive
    (addons.buildKodiAddon {
      pname = "steam-library";
      namespace = "plugin.program.steamlibrary";
      version = "1.0.0";
      src = ./library;
      meta.license = lib.licenses.gpl2Only;
    })
    (addons.buildKodiAddon {
      pname = "tv-remote";
      namespace = "game.controller.remote";
      version = addons.controller-topology-project.version;
      src = addons.controller-topology-project.src;
      sourceDir = "addons/game.controller.remote";
      meta.license = addons.controller-topology-project.meta.license;
    })
    (addons.buildKodiAddon {
      pname = "steam-bigpicture";
      namespace = "script.nixos.steam";
      version = "1.2.0";
      src = addons.steam-launcher.src;
      installPhase = ''
        dest="$out/share/kodi/addons/script.nixos.steam"
        mkdir -p "$dest"
        cp script.steam.launcher/{icon.png,LICENSE.txt} "$dest/"
        cp ${./addon.xml} "$dest/addon.xml"
        notice="$out/share/kodi/addons/service.nixos.steam.notice"
        mkdir -p "$notice"
        cp ${./notice.py} "$notice/notice.py"
        cat > "$notice/addon.xml" <<'XML'
        <addon id="service.nixos.steam.notice" name="Steam launch notifications" version="1.2.0" provider-name="NixOS">
          <requires><import addon="xbmc.python" version="3.0.0"/></requires>
          <extension point="xbmc.service" library="notice.py"/>
          <extension point="xbmc.addon.metadata">
            <summary lang="en_GB">Show Steam startup errors when Kodi restarts.</summary>
            <platform>linux</platform>
          </extension>
        </addon>
        XML
        cp ${./default.py} "$dest/default.py"
        cp ${./bigpicture.py} "$dest/bigpicture.py"
        substituteInPlace "$dest/bigpicture.py" \
          --replace-fail '@steam@' '${steam}' \
          --replace-fail '@wmctrl@' '${pkgs.wmctrl}/bin/wmctrl' \
          --replace-fail '@openbox@' '${pkgs.openbox}/bin/openbox'
      '';
      meta.license = lib.licenses.gpl2Only;
    })
  ]);
  # Kodi enables new optional system add-ons on first discovery.
  kodi = packagedKodi.overrideAttrs (old: {
    postBuild = old.postBuild + ''
      system="$out/share/kodi/system"
      if test -L "$system"; then
        original=$(readlink -f "$system")
        unlink "$system"
        mkdir "$system"
        ln -s "$original"/* "$system/"
      fi
      manifest="$system/addon-manifest.xml"
      grep -q '</addons>' "$manifest"
      sed '/<\/addons>/i\  <addon optional="true">script.nixos.steam</addon>\n  <addon optional="true">service.nixos.steam.notice</addon>\n  <addon optional="true">game.controller.remote</addon>\n  <addon optional="true">plugin.program.steamlibrary</addon>' "$manifest" > "$manifest.new"
      mv -f "$manifest.new" "$manifest"
    '';
  });
  session = pkgs.runCommand "kodi-controller-session" { } ''
    mkdir -p "$out/bin"
    ln -s ${kodi}/share "$out/share"
    cat > "$out/bin/kodi" <<'SCRIPT'
    #!${pkgs.runtimeShell}
    if [[ " $* " == *" --standalone "* && -n "$DISPLAY" && -z "$WAYLAND_DISPLAY" ]]; then
      exec ${pkgs.python3}/bin/python3 ${kodi}/share/kodi/addons/script.nixos.steam/bigpicture.py ${kodi}/bin/kodi "$@"
    fi
    exec ${kodi}/bin/kodi "$@"
    SCRIPT
    chmod +x "$out/bin/kodi"
    cat > "$out/bin/kodi-standalone" <<'SCRIPT'
    #!${pkgs.runtimeShell}
    exec "$(dirname "$0")/kodi" --standalone "$@"
    SCRIPT
    chmod +x "$out/bin/kodi-standalone"
  '';
in
{
  options.apps.kodi.enable = lib.mkEnableOption "Kodi with controller and Steam support";
  config = lib.mkIf config.apps.kodi.enable {
    programs.steam.enable = true;
    environment.systemPackages = [
      
      (pkgs.writeShellScriptBin "kodi-steam-setup" ''
        exec ${pkgs.python3}/bin/python3 ${./library/catalog.py}
      '')
      (pkgs.writeShellScriptBin "kodi-map-gamepad" ''
        exec ${pkgs.python3}/bin/python3 ${./map-gamepad.py} "$@"
      '')
    ];
    boot.kernelModules = [ "joydev" ];
    services.xserver.desktopManager.kodi = {
      enable = true;
      package = session;
    };
  };
}
