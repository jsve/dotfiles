# The Codex CLI, taken from OpenAI's prebuilt, signed release package instead of the
# nixpkgs `codex` package: that one compiles the Rust workspace from source and lags
# upstream releases by weeks.
#
# The version and checksum live in ./release.json. `just update-codex` downloads the
# release's codex-package tarball, verifies its Sigstore signature against the
# identity of OpenAI's release workflow for that tag, and only then rewrites the file.
#
# The package is installed untouched into $out, laid out as its codex-package.json
# describes: bin/ (codex, codex-code-mode-host, codex-exec-server), codex-path/ (rg) and
# codex-resources/ (bwrap, voice runtime). bin/codex is the real binary, with the rest
# of the package next to it. The binaries are static musl builds, so they need no
# patching.
{
  lib,
  stdenvNoCC,
  fetchurl,
  installShellFiles,
  zstd,
}:
let
  release = lib.importJSON ./release.json;
  system = stdenvNoCC.hostPlatform.system;
  target =
    {
      x86_64-linux = "x86_64-unknown-linux-musl";
    }
    .${system} or (throw "codex: no pinned upstream release for ${system}");
in
stdenvNoCC.mkDerivation {
  pname = "codex";
  inherit (release) version;

  src = fetchurl {
    url = "https://github.com/openai/codex/releases/download/rust-v${release.version}/codex-package-${target}.tar.zst";
    sha256 = release.sha256.${system};
  };

  nativeBuildInputs = [
    installShellFiles
    zstd
  ];
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  dontFixup = true; # no stripping, no patchelf, no shebang rewriting

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -R bin codex-package.json codex-path codex-resources "$out/"
    # Same completions as the nixpkgs package. HOME points into the build directory so
    # codex writes nothing outside it.
    HOME="$TMPDIR" CODEX_HOME="$TMPDIR/codex-home" installShellCompletion --cmd codex \
      --bash <("$out/bin/codex" completion bash) \
      --fish <("$out/bin/codex" completion fish) \
      --zsh <("$out/bin/codex" completion zsh)
    runHook postInstall
  '';

  meta = {
    description = "OpenAI Codex CLI, from upstream's prebuilt signed release";
    homepage = "https://github.com/openai/codex";
    changelog = "https://github.com/openai/codex/releases/tag/rust-v${release.version}";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "codex";
    platforms = [ "x86_64-linux" ];
  };
}
