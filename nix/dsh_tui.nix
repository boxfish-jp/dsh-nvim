{ dsh, dshTuiProfile, lib, writeShellScriptBin }:
(writeShellScriptBin "dsh-tui" ''
  home="''${DSH_HOME:-$PWD/.dsh-home}"
  profile="$home/profiles/dsh-tui"
  skeleton="${dshTuiProfile}/share/profile"
  mkdir -p "$profile"
  current=$(readlink "$profile/node_modules" 2>/dev/null || true)
  managed=0
  case "$current" in
    *"-dsh-nvim-profile-dsh-tui-"*"/share/profile/node_modules") managed=1 ;;
  esac
  if [ ! -e "$profile/package.json" ] || [ "$managed" = 1 ]; then
    cp "$skeleton/package.json" "$profile/package.json"
  fi
  if [ ! -e "$profile/pnpm-workspace.yaml" ] || [ "$managed" = 1 ]; then
    cp "$skeleton/pnpm-workspace.yaml" "$profile/pnpm-workspace.yaml"
  fi
  for file in cordis.yml cordis.patch.yml; do
    if [ ! -e "$profile/$file" ]; then
      cp "$skeleton/$file" "$profile/$file"
    fi
  done
  chmod u+w "$profile/package.json" "$profile/pnpm-workspace.yaml" "$profile/cordis.yml" "$profile/cordis.patch.yml"
  if [ ! -e "$profile/node_modules" ] || [ "$managed" = 1 ]; then
    rm -rf "$profile/node_modules"
    ln -s "$skeleton/node_modules" "$profile/node_modules"
  fi
  export DSH_HOME="$home"
  exec "${lib.getExe dsh}" dsh-tui "$@"
'').overrideAttrs (_: { meta.mainProgram = "dsh-tui"; })
