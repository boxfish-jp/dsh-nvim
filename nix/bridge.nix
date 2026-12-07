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
  npmDepsHash = "sha256-1g2+mnOg2RehHXrkh03oadhl7+OUvgnKe+HUjd0/FAs=";
  dontNpmBuild = true;
  postInstall = ''
    mkdir -p $out/share
    mv $out/lib/node_modules/dsh-nvim $out/share/dsh-nvim
    rmdir $out/lib/node_modules $out/lib
  '';
}
