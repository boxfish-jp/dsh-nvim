{ dsh, dshTuiProfile, lib, writeShellScriptBin }:
(writeShellScriptBin "dsh-tui" ''
  set -eu
  # 既定DSH_HOMEはカレントディレクトリ配下のプロジェクト毎ホーム(.dsh-home)。サブディレクトリから起動するとその場所に作られる
  home="''${DSH_HOME:-$PWD/.dsh-home}"
  profile="$home/profiles/dsh-tui"
  skeleton="${dshTuiProfile}/share/profile"
  mkdir -p "$profile"
  current=$(readlink "$profile/node_modules" 2>/dev/null || true)
  managed=0
  # managed判定はストアパス名(-dsh-nvim-profile-dsh-tui-)の文字列一致に依存する。プロファイルのパッケージ名を変えたら追随すること
  case "$current" in
    *"-dsh-nvim-profile-dsh-tui-"*"/share/profile/node_modules") managed=1 ;;
  esac
  # managedプロファイルではpackage.json/pnpm-workspace.yaml/pnpm-lock.yamlは起動毎にskeletonで上書きされるため編集禁止。カスタマイズ点はcordis.patch.ymlのみ
  if [ ! -e "$profile/package.json" ] || [ "$managed" = 1 ]; then
    cp "$skeleton/package.json" "$profile/package.json"
    chmod u+w "$profile/package.json"
  fi
  if [ ! -e "$profile/pnpm-workspace.yaml" ] || [ "$managed" = 1 ]; then
    cp "$skeleton/pnpm-workspace.yaml" "$profile/pnpm-workspace.yaml"
    chmod u+w "$profile/pnpm-workspace.yaml"
  fi
  if [ ! -e "$profile/pnpm-lock.yaml" ] || [ "$managed" = 1 ]; then
    cp "$skeleton/pnpm-lock.yaml" "$profile/pnpm-lock.yaml"
    chmod u+w "$profile/pnpm-lock.yaml"
  fi
  for file in cordis.yml cordis.patch.yml; do
    if [ ! -e "$profile/$file" ]; then
      cp "$skeleton/$file" "$profile/$file"
      chmod u+w "$profile/$file"
    fi
  done
  if [ ! -e "$profile/node_modules" ] || [ "$managed" = 1 ]; then
    rm -rf "$profile/node_modules"
    ln -s "$skeleton/node_modules" "$profile/node_modules"
  fi
  export DSH_HOME="$home"
  exec "${lib.getExe dsh}" dsh-tui "$@"
'').overrideAttrs (_: { meta.mainProgram = "dsh-tui"; })
