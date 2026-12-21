{ lib, wrapNeovimUnstable, neovim-unwrapped, vimPlugins, nodejs_24, vimPlugin, bridge, writeShellScriptBin }:
let
  node = lib.getExe nodejs_24;
  entry = "${bridge}/share/dsh-nvim/src/runtime/startup.ts";
  wrapped = wrapNeovimUnstable neovim-unwrapped {
    withNodeJs = true;
    plugins = [
      vimPlugin
      vimPlugins.neo-tree-nvim
      vimPlugins.plenary-nvim
      vimPlugins.nui-nvim
      vimPlugins.nvim-web-devicons
      vimPlugins.snacks-nvim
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
      vim.g.mapleader = ' '
      vim.g.have_nerd_font = true
      require('snacks').setup({
        input = { enabled = true },
        picker = { enabled = true, ui_select = true },
        notifier = { enabled = true },
      })
      require('dsh_nvim').setup({
        node_cmd = '${node}',
        bridge_entry = '${entry}',
      })
      require('neo-tree').setup({
        sources = { 'filesystem', 'buffers', 'git_status', 'document_symbols', 'dsh_nvim.neotree' },
      })
      vim.keymap.set('n', '<leader>e', '<cmd>Neotree toggle source=dsh_sessions<cr>', { desc = 'DSH セッション一覧' })
      vim.keymap.set('n', '<leader>c', '<cmd>DshChat<cr>', { desc = 'DSH チャット' })
      vim.keymap.set('n', '<leader>D', '<cmd>DshMenu<cr>', { desc = 'DSH コマンド' })
      vim.keymap.set("n", "<C-h>", "<C-w><C-h>", { desc = "左のウィンドウにフォーカスを移動" })
      vim.keymap.set("n", "<C-l>", "<C-w><C-l>", { desc = "右のウィンドウにフォーカスを移動" })
      vim.keymap.set("n", "<C-j>", "<C-w><C-j>", { desc = "下のウィンドウにフォーカスを移動" })
      vim.keymap.set("n", "<C-k>", "<C-w><C-k>", { desc = "上のウィンドウにフォーカスを移動" })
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
