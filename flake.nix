{
  # stolen from https://github.com/ironicbadger/nix-config/blob/main/flake.nix
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-darwin.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin.url = "github:lnl7/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    nix-homebrew.url = "github:zhaofengli-wip/nix-homebrew";
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
    homebrew-bundle = {
      url = "github:homebrew/homebrew-bundle";
      flake = false;
    };

    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    nixGL.url = "github:nix-community/nixGL";
    nixGL.inputs.nixpkgs.follows = "nixpkgs";

    elephant.url = "github:abenz1267/elephant";

    walker = {
      url = "github:abenz1267/walker";
      inputs.elephant.follows = "elephant";
    };

    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";

    mac-app-util = {
      # mac-app-util fixes spotlight in mac os
      # temp fix from https://github.com/hraban/mac-app-util/issues/39
      url = "github:hraban/mac-app-util";
      inputs.cl-nix-lite.url = "github:r4v3n6101/cl-nix-lite/url-fix";
    };

  };

  outputs =
    { ... }@inputs:
    with inputs;
    let
      inherit (self) outputs;

      stateVersion = "25.05"; # Never change this. Or probably. read up beforehand if you must.
      libx = import ./lib { inherit inputs outputs stateVersion; };

    in
    {

      darwinConfigurations = {
        # we automatically pick the configuration based on hostname in the justfile. make sure the output here matches the hostname.
        JsChBlackBook = libx.mkDarwin {
          hostname = "JsChBlackBook";
          username = "chblackbook";
        };
      };

      linuxConfigurations = {
        JsFlowdora = libx.mkLinux {
          hostname = "JsFlowdora";
          username = "johan";
        };
      };

      # NixOS guests for sandboxed coding-agent VMs on JsFlowdora. Every file
      # hosts/vms/clanker-boxes/boxes/<name>.nix declares a box called <name>: it builds on
      # base.nix and overrides what that box needs, including its CPUs, memory and disk.
      # A VM applies the entry named after its Incus instance and falls back to
      # clanker-boxes-base when no file has its name.
      nixosConfigurations =
        let
          inherit (nixpkgs) lib;
          boxesDir = ./hosts/vms/clanker-boxes/boxes;
          mkClankerBox =
            modules:
            lib.nixosSystem {
              system = "x86_64-linux";
              modules = [
                home-manager.nixosModules.home-manager
                ./hosts/vms/clanker-boxes/base.nix
              ]
              ++ modules;
            };
          boxFiles = lib.filterAttrs (file: kind: kind == "regular" && lib.hasSuffix ".nix" file) (
            lib.optionalAttrs (builtins.pathExists boxesDir) (builtins.readDir boxesDir)
          );
          mkNamedBox =
            file: _:
            let
              name = lib.removeSuffix ".nix" file;
            in
            # The box finds its entry by its Incus instance name, which allows only these.
            assert lib.assertMsg (
              builtins.match "[A-Za-z0-9-]+" name != null && name != "clanker-boxes-base"
            ) "boxes/${file}: a box name may only use letters, digits and '-', and cannot be clanker-boxes-base";
            lib.nameValuePair name (mkClankerBox [
              { networking.hostName = name; }
              (boxesDir + "/${file}")
            ]);
        in
        {
          # The image new VMs start from (see `just flowdora clanker-image`), and the
          # configuration of any box that has no file in boxes/.
          clanker-boxes-base = mkClankerBox [ ];
        }
        // lib.mapAttrs' mkNamedBox boxFiles;
    };

}
