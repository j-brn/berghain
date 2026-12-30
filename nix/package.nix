{
  lib,
  buildGoModule,
  importNpmLock,
  nodejs,
}:
let
  rootGoFiles = lib.filter (lib.hasSuffix ".go") (lib.attrNames (builtins.readDir ../.));
in
buildGoModule (finalAttrs: {
  pname = "berghain";
  version = "0.3.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions (
      map (name: ../. + "/${name}") rootGoFiles
      ++ [
        ../go.mod
        ../go.sum
        ../cmd
        ../web
      ]
    );
  };

  vendorHash = "sha256-VULh5LTFMOpMBRb0fc5Te7YTnqBGTQvo1IEMZNYJFoE=";

  npmRoot = "web";
  npmDeps = importNpmLock { npmRoot = ../web; };

  nativeBuildInputs = [
    nodejs
    importNpmLock.npmConfigHook
  ];

  # The vendoring derivation has no npm dependencies for the hook to install.
  overrideModAttrs = _: previousAttrs: {
    nativeBuildInputs = lib.remove importNpmLock.npmConfigHook previousAttrs.nativeBuildInputs;
  };

  subPackages = [ "cmd/spop" ];

  env.CGO_ENABLED = 0;

  ldflags = [
    "-s"
    "-w"
  ];

  postBuild = ''
    npm --prefix web run build
  '';

  # subPackages would otherwise leave the tests of the library package out.
  preCheck = ''
    unset subPackages
  '';

  postCheck = ''
    npm --prefix web test
  '';

  postInstall = ''
    mv "$out/bin/spop" "$out/bin/berghain"
    mkdir -p "$out/share/berghain"
    cp -r web/dist/default web/dist/native-crypto "$out/share/berghain/"
  '';

  meta = {
    description = "A Go and HAProxy-powered bouncer, ensuring that only the coolest browsers get access to the backend party!";
    homepage = "https://github.com/DropMorePackets/berghain";
    changelog = "https://github.com/DropMorePackets/berghain/blob/v${finalAttrs.version}/CHANGELOG.md";
    license = lib.licenses.asl20;
    mainProgram = "berghain";
    platforms = lib.platforms.linux;
  };
})
