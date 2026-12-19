{ lib, buildNpmPackage, nodejs_24 }:
buildNpmPackage {
  pname = "dsh-nvim";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../package.json
      ../package-lock.json
      ../src
    ];
  };
  nodejs = nodejs_24;
  npmDepsHash = "sha256-T81Yb6rXsJVfSfR3v4bsbjsP/YK1Wv3W1tmHSAM0kbo=";
  dontNpmBuild = true;
  postInstall = ''
    mkdir -p $out/share
    mv $out/lib/node_modules/dsh-nvim $out/share/dsh-nvim
    rmdir $out/lib/node_modules $out/lib
  '';
}
