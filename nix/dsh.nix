{ bash, buildNpmPackage, jq, lib, makeWrapper, nodejs_24, fetchurl }:
buildNpmPackage {
  pname = "dsh";
  version = "0.3.0-rc.1";
  src = fetchurl {
    url = "https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.1.tgz";
    hash = "sha512-phmaf91dmom0fQ7aHhLz37fV8jl6NAbpZYCUd3/g8AJ6ifwRvly5bWRr9nzgoAFPJ/n0SGiGgJG9ksaSLmWPKA==";
  };
  sourceRoot = "package";
  # 版上げ手順: 新版tarballのdependenciesからpackage-lockを再生成してnix/dsh-package-lock.jsonを置換し、npmDepsHashを取り直す
  postPatch = ''
    cp ${./dsh-package-lock.json} package-lock.json
    ${lib.getExe jq} 'del(.devDependencies)' package.json > package.json.tmp
    mv package.json.tmp package.json
  '';
  nodejs = nodejs_24;
  npmDepsHash = "sha256-0wnFuDMEf48lCfYQxUok2XXorM+q1tQtYceaMK/AoCs=";
  dontNpmBuild = true;
  nativeBuildInputs = [ makeWrapper ];
  # app-bootのinternal modules読み込みはnix nodeでaddon検出が失敗するため素のrequireへ差し替え、--expose-internalsで起動する（mkdsh-nixの既存パッチと同等）
  postInstall = ''
    appBoot=$out/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-app-boot/lib/index.js
    grep -qF 'const addon = createRequire(import.meta.url)("node-addon-require-builtin");' $appBoot
    sed -i 's|const addon = createRequire(import.meta.url)("node-addon-require-builtin");|const addon = { requireBuiltin: createRequire(import.meta.url) };|' $appBoot
    worker=$out/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-app-boot/lib/worker/profile-resolution-bootstrap.js
    grep -qF 'const addon = createRequire(import.meta.url)("node-addon-require-builtin");' $worker
    sed -i 's|const addon = createRequire(import.meta.url)("node-addon-require-builtin");|const addon = { requireBuiltin: createRequire(import.meta.url) };|' $worker
    inspector=$out/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-experimental-inspector/lib/index.js
    grep -qF 'execArgv: []' $inspector
    sed -i 's|execArgv: \[\]|execArgv: ["--expose-internals"]|' $inspector
    terminalBash=$out/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-terminal-bash/lib/index.js
    grep -qF 'const DEFAULT_BASH_SHELL = "/bin/bash";' $terminalBash
    sed -i 's|const DEFAULT_BASH_SHELL = "/bin/bash";|const DEFAULT_BASH_SHELL = "${lib.getExe bash}";|' $terminalBash
    rm -f $out/bin/dsh
    makeWrapper ${lib.getExe nodejs_24} $out/bin/dsh --argv0 dsh --add-flags "--expose-internals $out/lib/node_modules/@deepseek-ai/dsh/lib/bin.js"
  '';
  meta.mainProgram = "dsh";
}
