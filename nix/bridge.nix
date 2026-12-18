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
  npmDepsHash = "sha256-EPEn5U1SKe81sIv8Vh1cAG+8aMliX7H93DJytN0qY0Q=";
  dontNpmBuild = true;
  postInstall = ''
    mkdir -p $out/share
    mv $out/lib/node_modules/dsh-nvim $out/share/dsh-nvim
    rmdir $out/lib/node_modules $out/lib
  '';
}
