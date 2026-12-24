# dsh-nvim

DSH の Neovim フロントエンドです。セッションを選んで、Neovim の中でチャットできます。DSH 本体と `dsh web` サーバはこのリポジトリでは提供しません。

## 動作環境

- Neovim 0.10 以上（`nvim --version` で確認）
- Node.js 24.22.3 以上（24系）または 26.13.1 以上（`node --version` で確認）
- flake パッケージが用意されるのは Linux x86_64 です。lazy.nvim 経路は clone して `npm ci` する形のため、Linux x86_64 以外でも Node.js と Neovim が動く環境であれば導入できます（動作確認は Linux x86_64 のみです）。
- bridge（Neovim と DSH サーバをつなぐ中継プロセス）の依存は利用者が用意します。手元 clone では `npm ci` で入れます。
- DSH 側は `dsh web` を別に起動します。

## 導入

### lazy.nvim の例

```lua
{
  'boxfish-jp/dsh-nvim',
  build = 'npm ci',
  config = function()
    require('dsh_nvim').setup({
      node_cmd = 'node',
      bridge_entry = vim.fn.stdpath('data') .. '/lazy/dsh-nvim/src/runtime/startup.ts',
    })
  end,
}
```

ヘルプを使う場合は、インストール先の `doc` にタグを作成します。

```vim
:execute 'helptags ' .. stdpath('data') .. '/lazy/dsh-nvim/doc'
```

タグを作成したら `:help dsh_nvim` でヘルプを開けます。

`setup` の主な引数は次のとおりです。

| 引数 | 内容 |
| --- | --- |
| `node_cmd` | bridge を動かす Node.js のコマンドまたはパス |
| `bridge_entry` | bridge の入口（`src/runtime/startup.ts`） |
| `token_url` | 接続先 URL の事前指定（省略可） |

### bridge_entry の前提

- 手元 clone では、`src/runtime/startup.ts` と同じ clone の `node_modules`（`npm ci` 済み）が必要です。
- nix wrapper（`nix run .`）では、Node.js と bridge の場所が自動で渡ります。
- vimPlugin パッケージだけ（`lua` / `plugin` / `doc` のみ）を入れた場合は `src/runtime/startup.ts` が含まれません。既定の `bridge_entry` では起動できないため、存在する bridge の入口を明示してください。

## 最小の使い方

1. 別のターミナルで `dsh web` を起動し、表示されるトークン付き URL をすべてコピーします。サーバの場所だけの URL では接続できません。
2. Neovim で接続します。

```vim
:DshConnect http://localhost:3080/?token=xxxxxxxx
```

URL と token は `dsh web` の表示に置き換えます。

3. `:DshList` でセッションを選ぶとチャットが開きます。新しいセッションは `:DshNew [path]` です。
4. 入力欄に書いて `:w` で送信します。送信できたら入力欄は空になります。
5. 生成中は `Ctrl+C` で止めます。チャット画面の開閉は `:DshChat`、切断は `:DshShutdown` です。

## 画面 UI

選択画面と入力プロンプトは `vim.ui.select` / `vim.ui.input` を使います。
`snacks.nvim` などがこれらを置き換えていれば、その UI で開きます。
`nix run .` には `snacks.nvim` が同梱されています。
チャット画面は上が履歴、下が入力欄で、ともにタブ幅いっぱいの実分割です。
入力欄は入力内容の折り返しに合わせて伸縮し、本文は最大10行まで見えます。
空にすると最小に戻ります。
winbar とローカル statusline は本文の行数に含みません。
winbar にはモデル・エフォート・権限を表示します。
承認・質問やキューのパネルは入力欄の上にフロートで重なります。

## 統合ラッパー

`nix run .`（`packages.default`）は、DSH フロントエンドに Neovim 設定（`config/lua`）と
軽量な UI／編集補助プラグインを同梱した単体の Neovim です。
補完・LSP・フォーマットは含めません。`packages.vimPlugin` はプラグイン本体のみの構成です。

同梱するのは `snacks.nvim`、`neo-tree.nvim`（ファイルツリーと `dsh_sessions`）、
`which-key.nvim`、`noice.nvim`、`lualine.nvim`、`gitsigns.nvim`、
`trouble.nvim`、`flash.nvim`、`yanky.nvim`、`mini.icons` / `mini.pairs` / `mini.ai`、
`transparent.nvim`、`base16-nvim`、`nvim-treesitter`（markdown など）です。
配色は `config/lua/matugen.lua` の base16 パレットで、SIGUSR1 で再適用します。
matugen 本体は不要です。

主なキーは次のとおりです。

| キー | 動作 |
| --- | --- |
| `<leader>e` | DSH セッションツリー |
| `<leader>c` | DSH チャット |
| `<leader>D` | DSH コマンド一覧 |
| `<leader>fe` | ファイルツリー（ルート） |
| `<leader>E` / `<leader>fE` | ファイルツリー（cwd） |
| `<leader>ge` / `<leader>be` | Git / バッファツリー |
| `<leader><space>` / `<leader>/` | ファイル検索 / grep |
| `<leader>fR` | ファイルのリネーム |
| `<C-h/j/k/l>` | ウィンドウ移動 |

`NVIM_TERM=1` で引数なし起動すると下部に端末を開きます（`vt` / `oc` 用）。
`NVIM_TERM_CMD` で起動するコマンドを指定できます。
