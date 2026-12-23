{ config, lib, pkgs, pkgs-stable, pkgs-unstable, ylib, ... }:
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
    mango.enable = true;
    pinnacle.enable = true;
    neovim.enable = true;
    plymouth.enable = true;
    sddm.enable = true;
    thunar.enable = true;
  };
  programs.steam.enable = true;  
  modules = {
    audio = {
      base.enable = true;
      advanced.enable = true;
    };
    
    bluetooth.enable = true;
    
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
  
  programs.zsh = {
    enable = true;
  };
  
  
  environment.systemPackages = [
    #Apps
    (import ../pkgs/launcher/default.nix { pkgs = pkgs-unstable; })
    pkgs.mpv
    pkgs.wezterm
    pkgs.resources
    pkgs.git
    pkgs-unstable.brave-origin


  
    #Utils
    pkgs.bindfs
    pkgs.grim
    pkgs.slurp
    pkgs.playerctl
    pkgs.wlr-randr
    pkgs.ripgrep
    pkgs.wl-clipboard
    pkgs.lm_sensors
    pkgs.sysstat
    pkgs.brightnessctl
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
