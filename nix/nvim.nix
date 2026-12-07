{ lib, wrapNeovimUnstable, neovim-unwrapped, nodejs_24, vimPlugin, bridge }:
wrapNeovimUnstable neovim-unwrapped {
  withNodeJs = true;
  plugins = [ vimPlugin ];
  wrapRc = true;
  luaRcContent = ''
    require('dsh_nvim').setup({
      node_cmd = '${lib.getExe nodejs_24}',
      bridge_entry = '${bridge}/share/dsh-nvim/src/runtime/startup.ts',
    })
  '';
}
