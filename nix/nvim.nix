{ lib, wrapNeovimUnstable, neovim-unwrapped, nodejs_24, vimPlugin, bridge }:
let
  node = lib.getExe nodejs_24;
  entry = "${bridge}/share/dsh-nvim/src/runtime/startup.ts";
in
wrapNeovimUnstable neovim-unwrapped {
  withNodeJs = true;
  plugins = [ vimPlugin ];
  wrapRc = true;
  wrapperArgs = [
    "--set"
    "DSH_NVIM_NODE"
    node
    "--set"
    "DSH_NVIM_BRIDGE"
    entry
  ];
  luaRcContent = ''
    require('dsh_nvim').setup({
      node_cmd = '${node}',
      bridge_entry = '${entry}',
    })
  '';
}
