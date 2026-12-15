# `just update-codex` verifies OpenAI's Sigstore bundle before changing the pin.
# Keep the complete package together. Codex locates its helpers and resources
# relative to the real executable, including when started by T3.
{
  lib,
  stdenvNoCC,
  fetchurl,
  installShellFiles,
  zstd,
  versionCheckHook,
}:
let
  release = lib.importJSON ./release.json;
  target = "x86_64-unknown-linux-musl";
in
stdenvNoCC.mkDerivation {
  pname = "codex";
  inherit (release) version;

  src = fetchurl {
    url = "https://github.com/openai/codex/releases/download/rust-v${release.version}/codex-package-${target}.tar.zst";
    sha256 = release.sha256.${stdenvNoCC.hostPlatform.system};
  };

  nativeBuildInputs = [
    installShellFiles
    zstd
  ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    tar -xf "$src" -C "$out"

    # Codex refuses to create its helper links if its home is under TMPDIR.
    export HOME="$PWD" TMPDIR="$PWD/tmp"
    mkdir -p "$TMPDIR"
    for shell in bash fish zsh; do
      "$out/bin/codex" completion "$shell" > "$TMPDIR/codex.$shell"
      installShellCompletion --cmd codex "--$shell" "$TMPDIR/codex.$shell"
    done
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];
  versionCheckKeepEnvironment = [
    "HOME"
    "TMPDIR"
  ];

  meta = {
    description = "OpenAI Codex CLI";
    homepage = "https://github.com/openai/codex";
    changelog = "https://github.com/openai/codex/releases/tag/rust-v${release.version}";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "codex";
    platforms = [ "x86_64-linux" ];
  };
}
