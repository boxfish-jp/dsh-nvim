{ lib, wrapNeovimUnstable, neovim-unwrapped, vimPlugins, nodejs_24, vimPlugin, bridge }:
let
  node = lib.getExe nodejs_24;
  entry = "${bridge}/share/dsh-nvim/src/runtime/startup.ts";
in
wrapNeovimUnstable neovim-unwrapped {
  withNodeJs = true;
  plugins = [
    vimPlugin
    vimPlugins.neo-tree-nvim
    vimPlugins.plenary-nvim
    vimPlugins.nui-nvim
    vimPlugins.nvim-web-devicons
  ];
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
    require('neo-tree').setup({
      sources = { 'filesystem', 'buffers', 'git_status', 'document_symbols', 'dsh_nvim.neotree' },
      dsh_sessions = {
        window = {
          mappings = {
            ['<cr>'] = 'open_session',
          },
        },
      },
    })
  '';
}
