{
  inputs = {
    nixpkgs-stable.url = "nixpkgs/nixos-26.05";
    nixpkgs.url = "nixpkgs/nixos-unstable";

    flake-utils.url = "github:numtide/flake-utils";
    
    nypkgs = {
      url = "github:yunfachi/nypkgs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    
    impermanence.url = "github:nix-community/impermanence";
    musnix.url = "github:musnix/musnix";
    vibepanel.url = "github:prankstr/vibepanel";
    
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    silentSDDM = {
      url = "github:uiriansan/SilentSDDM";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    
    silentSDDM-stable = {
      url = "github:uiriansan/SilentSDDM";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };
    
    rehomify.url = ./pkgs/rehomify;

    themes = {
      url = ./pkgs/themes;
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-stable,
      nypkgs,
      silentSDDM,
      silentSDDM-stable,
      musnix,
      flake-utils,
      disko,
      impermanence,
      rehomify,
      sops-nix,
      vibepanel,
      ...
    }@inputs:
    let
      lib = nixpkgs.lib;
      system = "x86_64-linux";
      
      pkgs-stable = import nixpkgs-stable {
        inherit system;
        config.allowUnfree = true;
        overlays = commonOverlays;
      };
      
      pkgs-unstable = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
        overlays = commonOverlays;
      };

      commonModules = [
        musnix.nixosModules.musnix
        disko.nixosModules.disko
        impermanence.nixosModules.default
        rehomify.nixosModules.rehomify
        sops-nix.nixosModules.sops
      ];

      commonOverlays = [
        vibepanel.overlays.default
      ];

      mkHost = { hostname, pkgs, systemBuilder, sddmPkg }: systemBuilder {
        inherit system;
        
        pkgs = pkgs;
        
        specialArgs = {
          sddmTheme = sddmPkg.override { theme = "default"; };
          inherit pkgs-stable pkgs-unstable inputs;
          ylib = inputs.nypkgs.lib.${system};
        };

        modules = commonModules ++ [
          ./hosts/${hostname}
          { networking.hostName = hostname; }
          { environment.defaultPackages = lib.mkForce []; }
        ];
      };

      hostDict = builtins.fromJSON (builtins.readFile ./hosts/hosts.json);

      installerPython = pkgs-stable.python3.withPackages (ps: [ ps.pexpect ]);

      bitwardenLogin = pkgs-stable.writeScriptBin "installer-bitwarden-login" (
        "#!${installerPython}/bin/python3\n" + builtins.readFile ./bin/nix/bitwarden-login.py
      );

      install = pkgs-stable.writeShellApplication {
        name = "install";
        runtimeInputs = (with pkgs-stable; [
          newt
          git
          jq
          yq-go
          bitwarden-cli
          sops
          ssh-to-age
          openssh
          util-linux
          coreutils
          findutils
          gnugrep
          gnused
          gawk
          mkpasswd
        ]) ++ [ bitwardenLogin ];
        text = lib.removePrefix "#!/usr/bin/env bash\n" (builtins.readFile ./bin/nix/install.sh);
      };

      installerApp = {
        type = "app";
        program = "${install}/bin/install";
      };

      buildConfig = name: channel: mkHost {
        hostname = name;
        pkgs = if channel == "stable" then pkgs-stable else pkgs-unstable;
        systemBuilder = if channel == "stable"
          then nixpkgs-stable.lib.nixosSystem
          else nixpkgs.lib.nixosSystem;
        sddmPkg = if channel == "stable"
          then inputs.silentSDDM-stable.packages.${system}.default
          else inputs.silentSDDM.packages.${system}.default;
      };
    in
    {
      nixosConfigurations = lib.mapAttrs buildConfig hostDict;

      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt-tree;

      packages.${system}.install = install;

      apps.${system} = {
        default = installerApp;
        install = installerApp;
      };
    };
}
