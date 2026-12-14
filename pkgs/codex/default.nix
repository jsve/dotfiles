# The Codex CLI, taken from OpenAI's prebuilt, signed release package instead of the
# nixpkgs `codex` package: that one compiles the Rust workspace from source and lags
# upstream releases by weeks.
#
# The version and checksum live in ./release.json. `just update-codex` downloads the
# release's codex-package tarball, verifies its Sigstore signature against the
# identity of OpenAI's release workflow for that tag, and only then rewrites the file.
#
# The package is installed untouched, laid out as its codex-package.json describes:
# bin/ (codex, codex-code-mode-host, codex-exec-server), codex-path/ (rg) and
# codex-resources/ (bwrap, voice runtime). The binaries are static musl builds, so
# they need no patching.
{
  lib,
  stdenvNoCC,
  fetchurl,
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

  nativeBuildInputs = [ zstd ];
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  dontFixup = true; # no stripping, no patchelf, no shebang rewriting

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/libexec/codex" "$out/bin"
    cp -R bin codex-package.json codex-path codex-resources "$out/libexec/codex/"
    # A wrapper, not a symlink, so codex finds the rest of its package next to the
    # real binary whichever way it resolves its own path.
    printf '#!/bin/sh\nexec %s "$@"\n' "$out/libexec/codex/bin/codex" > "$out/bin/codex"
    chmod +x "$out/bin/codex"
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
