# Shared by the CLI and the app-server that T3 starts.
# https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/config/src/config_toml.rs#L549-L575
let
  autoUpdates = false;
in
{
  # The daemon reads this separately, from user preferences or system requirements.
  inherit autoUpdates;

  settings = {
    check_for_update_on_startup = autoUpdates;
    features = {
      # Use the installed CLI instead of starting a separately installed daemon.
      daemon_auto_start = false;
      in_app_updates = autoUpdates;
      statsig_gates = false;
    };
    analytics.enabled = false;
    feedback.enabled = false;
    # Explicit OTLP exporters work independently of analytics.enabled.
    otel = {
      exporter = "none";
      metrics_exporter = "none";
      trace_exporter = "none";
      log_user_prompt = false;
    };
  };
}
