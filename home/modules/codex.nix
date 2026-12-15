# Personal accounts on Fedora and macOS. Boxes enforce the same policy in /etc.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  policy = import ../../pkgs/codex/settings.nix;
in
{
  programs.codex = {
    enable = true;
    # Manage settings only on the Mac until we have a verified Darwin package.
    package = if pkgs.stdenv.hostPlatform.isLinux then pkgs.callPackage ../../pkgs/codex { } else null;
    mutableSettings = true;
    inherit (policy) settings;
  };

  # If started explicitly, the daemon reads its own updater preference. The
  # daemon_updates feature is only enforced via system requirements, not config.toml.
  # https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/app-server-daemon/src/settings.rs
  home.activation.codexDaemonSettings = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs;
      path = "${config.home.homeDirectory}/.codex/app-server-daemon/settings.json";
      format = "json";
      mode = "600";
      empty = "{}";
      staticSettings = pkgs.writeText "codex-daemon.json" (
        builtins.toJSON {
          updater.autoUpdateEnabled = policy.autoUpdates;
        }
      );
      jqOperation = "$dynamic * $static";
    }
  );
}
