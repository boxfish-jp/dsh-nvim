{
  description = "Neovim frontend for DSH";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" ];
      forSystem = system:
        let
          pkgs = import nixpkgs { inherit system; };
          bridge = pkgs.callPackage ./nix/bridge.nix { };
          dsh = pkgs.callPackage ./nix/dsh.nix { };
          dshTuiProfile = pkgs.callPackage ./nix/dsh_tui_profile.nix { };
          dshTui = pkgs.callPackage ./nix/dsh_tui.nix {
            inherit dsh dshTuiProfile;
          };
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
          packages.dsh = dsh;
          packages.dshTui = dshTui;
          packages.vimPlugin = vimPlugin;
          packages.default = pkgs.callPackage ./nix/nvim.nix {
            inherit vimPlugin bridge;
          };
          packages.full = pkgs.callPackage ./nix/nvim-full.nix {
            inherit vimPlugin bridge;
          };
          apps.dsh-tui = dshTui;
          devShells.default = pkgs.mkShell {
            packages = [ pkgs.nodejs_24 dsh ];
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
      apps = column "apps";
      devShells = column "devShells";
    };
}
