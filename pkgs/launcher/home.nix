{ pkgs, ... }:
{
  home.packages = [ (import ./default.nix { inherit pkgs; }) ];
  dconf.enable = true;
}
