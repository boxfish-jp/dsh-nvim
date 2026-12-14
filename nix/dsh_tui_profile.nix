{ fetchPnpmDeps, lib, nodejs_24, pnpm_10, pnpmConfigHook, stdenv }:
stdenv.mkDerivation (finalAttrs: {
  pname = "dsh-nvim-profile-dsh-tui";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../dsh-tui;
    fileset = lib.fileset.unions [
      ../dsh-tui/package.json
      ../dsh-tui/pnpm-lock.yaml
      ../dsh-tui/pnpm-workspace.yaml
      ../dsh-tui/cordis.yml
      ../dsh-tui/cordis.patch.yml
    ];
  };
  nativeBuildInputs = [ nodejs_24 pnpmConfigHook pnpm_10 ];
  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_10;
    fetcherVersion = 3;
    hash = "sha256-iBWAJP8JHSt9h6qiWi/CMwGSY4R7PCNsGnSby665ppk=";
  };
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/profile
    cp package.json pnpm-lock.yaml cordis.yml cordis.patch.yml pnpm-workspace.yaml $out/share/profile/
    mv node_modules $out/share/profile/node_modules
    runHook postInstall
  '';
})
