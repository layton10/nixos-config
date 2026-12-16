{ config, lib, pkgs, pkgs-stable, pkgs-unstable, inputs, ...}:
{
  environment.etc."xdg/assets".source = ./assets;
  
  fonts.packages = with pkgs; [
    pkgs.nerd-fonts.blex-mono
    pkgs.nerd-fonts.terminess-ttf
    pkgs.nerd-fonts.jetbrains-mono
    
  ];
  
  fonts.fontconfig.enable = true;
  fonts.fontconfig.antialias = true;
  fonts.fontconfig.hinting = {
    enable = true;
    style = "full";
  };
  
  fonts.fontconfig.subpixel = {
    lcdfilter = "default";
    rgba = "rgb";
  };
  
  
  environment.systemPackages = with pkgs; [
    pywal
    gtk3
    gtk4
    volantes-cursors
    glib

    inputs.themes.packages.${pkgs.stdenv.hostPlatform.system}.graphite-dark
    inputs.themes.packages.${pkgs.stdenv.hostPlatform.system}.tela-circle-black
    hicolor-icon-theme
    adwaita-icon-theme
  ];
}
