{ pkgs, lib, ... }:
{
  programs.claude-code = {
    enable = true;
    mutableSettings = true;
    settings.attribution = import ./attribution.nix;

    # Homebrew supplies the Mac binary. On Linux, keep nixpkgs' packaging but
    # use the signed manifest verified by `just update-claude`.
    package =
      if pkgs.stdenv.hostPlatform.isLinux then
        pkgs.claude-code.override { manifest = lib.importJSON ./manifest.json; }
      else
        null;
  };
}
