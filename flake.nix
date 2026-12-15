{
  description = "Neovim frontend for DSH";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs, nixpkgs-unstable }:
    let
      systems = [ "x86_64-linux" ];
      forSystem = system:
        let
          pkgs = import nixpkgs { inherit system; };
          pkgsUnstable = import nixpkgs-unstable { inherit system; };
          bridge = pkgs.callPackage ./nix/bridge.nix { };
          dsh = pkgsUnstable.callPackage ./nix/dsh.nix { };
          dshTuiProfile = pkgsUnstable.callPackage ./nix/dsh_tui_profile.nix { };
          dshTui = pkgsUnstable.callPackage ./nix/dsh_tui.nix {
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
          apps.dsh-tui = {
            type = "app";
            program = pkgsUnstable.lib.getExe dshTui;
          };
          devShells.default = pkgsUnstable.mkShell {
            packages = [ pkgsUnstable.nodejs_24 dsh ];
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
