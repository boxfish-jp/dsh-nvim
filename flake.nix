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
          nodeDeps = ''
            export npm_config_cache="''${npm_config_cache:-$PWD/.npm-cache}"
            if [ ! -d node_modules ]; then
              npm ci
            fi
          '';
          testApp = pkgsUnstable.writeShellApplication {
            name = "test";
            runtimeInputs = [ pkgsUnstable.nodejs_24 pkgsUnstable.neovim ];
            text = ''
              ${nodeDeps}
              npm test
              nvim --headless --clean -l test/lua/run.lua
            '';
          };
          lintApp = pkgsUnstable.writeShellApplication {
            name = "lint";
            runtimeInputs = [ pkgsUnstable.biome pkgsUnstable.lua5_1.pkgs.luacheck ];
            text = ''
              biome lint .
              luacheck lua plugin test/lua
            '';
          };
          formatApp = pkgsUnstable.writeShellApplication {
            name = "format";
            runtimeInputs = [ pkgsUnstable.biome pkgsUnstable.stylua ];
            text = ''
              biome format --write .
              stylua lua plugin test/lua
            '';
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
          apps.test = {
            type = "app";
            program = "${testApp}/bin/test";
          };
          apps.lint = {
            type = "app";
            program = "${lintApp}/bin/lint";
          };
          apps.format = {
            type = "app";
            program = "${formatApp}/bin/format";
          };
          devShells.default = pkgsUnstable.mkShell {
            packages = [ pkgsUnstable.nodejs_24 pkgsUnstable.neovim pkgsUnstable.stylua pkgsUnstable.lua5_1.pkgs.luacheck pkgsUnstable.biome dsh ];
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
