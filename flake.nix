{
  description = "Neovim frontend for DSH";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" ];
      forSystem = system:
        let
          pkgs = import nixpkgs { inherit system; };
          bridge = pkgs.callPackage ./nix/bridge.nix { };
          vimPlugin = pkgs.vimUtils.buildVimPlugin {
            pname = "dsh-nvim";
            version = "0.1.0";
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.unions [
                ./lua
                ./plugin
                ./doc
              ];
            };
          };
        in
        {
          packages.bridge = bridge;
          packages.vimPlugin = vimPlugin;
          packages.default = pkgs.callPackage ./nix/nvim.nix {
            inherit vimPlugin bridge;
          };
          packages.full = pkgs.callPackage ./nix/nvim-full.nix {
            inherit vimPlugin bridge;
          };
        };
      column = attr: builtins.listToAttrs (map
        (system: {
          name = system;
          value = (forSystem system).${attr};
        })
        systems);
    in
    {
      packages = column "packages";
    };
}
