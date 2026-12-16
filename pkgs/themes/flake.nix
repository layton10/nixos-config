{
  description = "Neutral Graphite Dark and Tela Circle Black without application icon overrides";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }: {
    packages = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in
      rec {
        graphite-dark = pkgs.stdenvNoCC.mkDerivation {
          pname = "graphite-dark-neutral";
          version = "1.1";
          src = ./src/Graphite-Dark-Neutral.tar.gz;
          dontConfigure = true;
          dontBuild = true;

          installPhase = ''
            runHook preInstall
            theme="$out/share/themes/Graphite-Dark-Neutral"
            mkdir -p "$theme"
            cp -a ./. "$theme/"
            runHook postInstall
          '';
          meta = {
            description = "Graphite Dark GTK theme with neutral gray accents and no overshoot effect";
            platforms = pkgs.lib.platforms.linux;
          };
        };

        tela-circle-black = pkgs.stdenvNoCC.mkDerivation {
          pname = "tela-circle-black-no-apps";
          version = "1.0";
          src = ./src/Tela-circle-black-no-apps.tar.gz;
          dontConfigure = true;
          dontBuild = true;

          installPhase = ''
            runHook preInstall
            theme="$out/share/icons/Tela-circle-black-no-apps"
            mkdir -p "$theme"
            cp -a ./. "$theme/"
            "${pkgs.buildPackages.gtk3.out}/bin/gtk-update-icon-cache" --force --index-only "$theme"
            runHook postInstall
          '';
          meta = {
            description = "Tela Circle Black without application icon overrides";
            platforms = pkgs.lib.platforms.linux;
          };
        };

        default = pkgs.symlinkJoin {
          name = "graphite-tela-themes";
          paths = [ graphite-dark tela-circle-black ];
        };
      }
    );
  };
}
