{ config, lib, pkgs, pkgs-stable, pkgs-unstable, ylib, ... }:
let
  quicklauncher = import ../pkgs/launcher/default.nix { inherit pkgs; };
in
{
  imports = ylib.umport {
    paths = [
      ../config/modules
      ../config/apps
    ];
    recursive = false;
  };

  apps = {
    vibepanel.enable = true;
    kodi.enable = true;
    labwc.enable = true;
    mango.enable = true;
    pinnacle.enable = true;
    neovim.enable = true;
    plymouth.enable = true;
    sddm.enable = true;
    thunar.enable = true;
    walker.enable = true;
  };
  
  modules = {
    audio = {
      base.enable = true;
      advanced.enable = true;
    };
    bluetooth.enable = true;
    gaming.enable = true;
    graphics.enable = true;
    networking = {
      enable = true;
      vpn.enable = true;
    };
    virtualization = {
      virt-manager.enable = true;
      podman.enable = true;
    };
  };
  
  
  security.rtkit.enable = true;
  
  programs.zsh = {
    enable = true;
  };
  
  services.udisks2.enable = true;
  
  systemd.user.services.quicklauncher-preload = {
    description = "Preload Quicklauncher for the Wayland session";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    unitConfig.ConditionEnvironment = "WAYLAND_DISPLAY";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.writeShellScript "quicklauncher-preload" ''
        state="''${XDG_STATE_HOME:-$HOME/.local/state}/nix"
        export PATH="/run/wrappers/bin:$state/profile/bin:$state/profiles/home-manager/bin:$HOME/.local/bin:$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:/run/current-system/sw/bin:$PATH"
        export XDG_DATA_DIRS="$state/profile/share:$state/profiles/home-manager/share:$HOME/.nix-profile/share:/etc/profiles/per-user/$USER/share:/run/current-system/sw/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
        case "''${XDG_CURRENT_DESKTOP,,}" in
          *pinnacle*) export XDG_DATA_DIRS="/etc/pinnacle/share:$XDG_DATA_DIRS" ;;
        esac
        exec ${quicklauncher}/bin/quicklauncher --preload
      ''}";
    };
  };

  environment.systemPackages = with pkgs; [
    #Apps
    mpv
    wezterm
    resources
    brave-origin
    quicklauncher
    (import ../pkgs/quickcapture { inherit pkgs; })
  
    wget
    git
    unzip
    tree
    sops
    
    #Utils
    bindfs
    grim
    slurp
    playerctl
    wlr-randr
    ripgrep
    wl-clipboard
    lm_sensors
    sysstat
  ];


  environment.persistence."/persist" = {
    directories = [
      "/etc/mullvad-vpn"
      {
        directory = "/var/lib/colord";
        user = "colord";
        group = "colord";
        mode = "u=rwx,g=rx,o=";
      }
    ];
    files = [
    ];
  };
}
