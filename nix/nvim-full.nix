{ lib, wrapNeovimUnstable, neovim-unwrapped, vimPlugins, nodejs_24, vimPlugin, bridge, writeShellScriptBin }:
let
  node = lib.getExe nodejs_24;
  entry = "${bridge}/share/dsh-nvim/src/runtime/startup.ts";
  nvimConfigTree = lib.fileset.toSource {
    root = ../config;
    fileset = ../config;
  };
  wrapped = wrapNeovimUnstable neovim-unwrapped {
    withNodeJs = true;
    plugins = [
      vimPlugin
      vimPlugins.neo-tree-nvim
      vimPlugins.plenary-nvim
      vimPlugins.nui-nvim
      vimPlugins.nvim-web-devicons
      vimPlugins.snacks-nvim
      vimPlugins.transparent-nvim
      vimPlugins.base16-nvim
      vimPlugins.which-key-nvim
      vimPlugins.flash-nvim
      vimPlugins.yanky-nvim
      vimPlugins.noice-nvim
      vimPlugins.lualine-nvim
      vimPlugins.trouble-nvim
      vimPlugins.bufferline-nvim
      vimPlugins.mini-icons
      vimPlugins.mini-pairs
      vimPlugins.mini-ai
      vimPlugins.gitsigns-nvim
      (vimPlugins.nvim-treesitter.withPlugins (
        p: with p; [
          markdown
          markdown_inline
          lua
          nix
          json
          bash
        ]
      ))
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
      vim.opt.rtp:prepend('${nvimConfigTree}')
      dofile('${nvimConfigTree}/lua/init.lua')
      require('dsh_nvim').setup({
        node_cmd = '${node}',
        bridge_entry = '${entry}',
      })
      vim.keymap.set('n', '<leader>e', '<cmd>Neotree toggle source=dsh_sessions<cr>', { desc = 'DSH セッション一覧' })
      vim.keymap.set('n', '<leader>c', '<cmd>DshChat<cr>', { desc = 'DSH チャット' })
      vim.keymap.set('n', '<leader>D', '<cmd>DshMenu<cr>', { desc = 'DSH コマンド' })
      if vim.env.DSH_NVIM_TOKEN_URL ~= nil and vim.env.DSH_NVIM_TOKEN_URL ~= "" then
        local token_url = vim.env.DSH_NVIM_TOKEN_URL
        vim.env.DSH_NVIM_TOKEN_URL = nil
        vim.schedule(function()
          require('dsh_nvim').connect(token_url)
        end)
      end
    '';
  };
in
(writeShellScriptBin "dsh-nvim-full" ''
  args=()
  found=0
  seen_dashdash=0
  for arg in "$@"; do
    if [ "$seen_dashdash" -eq 0 ] && [ "$arg" = "--" ]; then
      seen_dashdash=1
      args+=("$arg")
      continue
    fi
    if [ "$found" -eq 0 ] && [ "$seen_dashdash" -eq 0 ]; then
      case "$arg" in
        http://*"?token="*|http://*"&token="*|https://*"?token="*|https://*"&token="*)
          DSH_NVIM_TOKEN_URL="$arg"
          found=1
          continue
          ;;
      esac
    fi
    args+=("$arg")
  done
  if [ "$found" -eq 1 ]; then
    export DSH_NVIM_TOKEN_URL
  else
    unset DSH_NVIM_TOKEN_URL
  fi
  exec "${wrapped}/bin/nvim" ''${args[@]+"''${args[@]}"}
'').overrideAttrs (_: { meta.mainProgram = "dsh-nvim-full"; })
