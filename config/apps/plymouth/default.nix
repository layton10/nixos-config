{ config, lib, pkgs, pkgs-stable, pkgs-unstable, ... }:
{
  options.apps.plymouth = {
    enable = lib.mkEnableOption "Enable kodi module";
  };
  config = lib.mkIf config.apps.plymouth.enable {
    boot = { 
      plymouth = {
        enable = true;
        theme = "eclipse";
        themePackages = [ (pkgs.callPackage ../../../pkgs/plymouth-theme/eclipse-white/default.nix {}) ];
      };
      initrd.kernelModules = [ 
        "amdgpu"
      ];
      
      consoleLogLevel = 3;
      kernelParams = [
        "quiet"
        "udev.log_level=3"
        "systemd.show_status=auto"
      ];
    };
  };
}
