# Install and configure Codex together on Fedora. Boxes enforce the same policy in /etc.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  policy = import ../../pkgs/codex/settings.nix;
  # Home Manager sets CODEX_HOME when home.preferXdgDirectories is enabled.
  codexHome = config.home.sessionVariables.CODEX_HOME or "${config.home.homeDirectory}/.codex";
in
{
  programs.codex = {
    enable = true;
    package = pkgs.callPackage ../../pkgs/codex { };
    mutableSettings = true;
    inherit (policy) settings;
  };

  # Both settings mergers run after linkGeneration. Make the directory private first.
  home.activation.codexHome = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
    run ${pkgs.coreutils}/bin/install -d -m 700 -- ${lib.escapeShellArg codexHome}
  '';

  # If started explicitly, the daemon reads its own updater preference. The
  # daemon_updates feature is only enforced via system requirements, not config.toml.
  # https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/app-server-daemon/src/settings.rs
  home.activation.codexDaemonSettings = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs;
      path = "${codexHome}/app-server-daemon/settings.json";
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
