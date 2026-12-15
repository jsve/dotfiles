# Shared NixOS configuration of the clanker boxes; each file in boxes/ builds on it.
# This repo is public and the Nix store is readable by every user, so nothing secret goes here.
{
  config,
  pkgs,
  lib,
  modulesPath,
  ...
}:
let
  # Where the Incus profile mounts the host's published folder, read-only.
  hostShare = "/mnt/host";
  # T3 Code's headless server, which the desktop app pairs with. Pinned in pkgs/t3-server.
  t3-server = pkgs.callPackage ../../../pkgs/t3-server { };
  # Same signed upstream release as on JsFlowdora. Pinned in pkgs/codex.
  codex = pkgs.callPackage ../../../pkgs/codex { };
  codexPolicy = import ../../../pkgs/codex/settings.nix;
  toml = pkgs.formats.toml { };
  # Local port of the T3 server. clanker-tailscale-join in the JsFlowdora justfile points
  # the Tailscale route to it.
  t3Port = 3773;
  # Telemetry off. These two are conventions that many tools read, so they are set for
  # every shell and every service in the box.
  telemetryOff = {
    DO_NOT_TRACK = "1";
    OTEL_SDK_DISABLED = "true";
  };
  # T3's own switches, set on the T3 service together with the two above. Its own
  # OpenTelemetry switch wins over the general one:
  # https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/packages/shared/src/otelEnvironment.ts#L254-L310
  # https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/packages/shared/src/otelEnvironment.ts#L345-L362
  # https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/apps/server/src/telemetry/AnalyticsService.ts#L150-L164
  t3TelemetryOff = {
    T3CODE_TELEMETRY_ENABLED = "false";
    T3CODE_OTEL_SDK_DISABLED = "true";
  };
in
{
  imports = [
    # Disk image, boot loader, DHCP networking and the Incus guest agent.
    "${modulesPath}/virtualisation/incus-virtual-machine.nix"
    ./resources.nix
  ];

  networking.hostName = lib.mkDefault "clanker-box";
  system.stateVersion = "26.11"; # NixOS release this guest was first built from; don't bump.

  nixpkgs.config.allowUnfree = true; # claude-code is unfree
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # The agents run as this user. It has no password and no sudo; the host
  # administers the VM as root through `incus exec`, so there is no SSH server.
  users.mutableUsers = false;
  # The Incus image module gives root an empty password; lock it instead. Nobody can
  # log in with a password at all, hence allowNoPasswordLogin.
  users.users.root.hashedPassword = lib.mkForce "!";
  users.allowNoPasswordLogin = true;
  users.users.clanker = {
    isNormalUser = true;
    uid = 1000;
    # Starts the user's systemd manager at boot, with no login, for the T3 server below.
    linger = true;
    shell = pkgs.zsh;
  };
  programs.zsh.enable = true; # required for zsh to be a login shell

  # The clanker user gets the same shell setup and command-line tools as the other
  # machines (home/core.nix), so a terminal in a VM behaves like one anywhere else.
  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;
  home-manager.users.clanker = {
    imports = [ ../../../home/core.nix ];
    home.stateVersion = "26.11"; # release first used for this user; don't bump.
  };

  # The same core command-line tools as the other machines, plus what the agents need.
  environment.systemPackages =
    import ../../common/system-packages-list.nix { inherit pkgs; }
    ++ (with pkgs; [
      git
      codex
      t3-server
      # Only the terminal definition, so shells in the box work from a Ghostty terminal.
      ghostty.terminfo
      # Same signed-manifest pin as home/modules/claude-code.
      (claude-code.override {
        manifest = lib.importJSON ../../../home/modules/claude-code/manifest.json;
      })
    ]);

  # Lets ordinary prebuilt Linux binaries run on NixOS. The T3 server needs it, and
  # so do the prebuilt tools that agents install through npm, pip and the like.
  programs.nix-ld.enable = true;

  # The general telemetry switches, for every shell and every service.
  environment.variables = telemetryOff;
  systemd.globalEnvironment = telemetryOff;

  # The agents' own settings, managed so that the agent user cannot override them:
  # telemetry off, and fewer credentials in the environment of the commands the agents run.
  #   https://code.claude.com/docs/en/env-vars.md
  #   https://code.claude.com/docs/en/managed-settings.md
  environment.etc."claude-code/managed-settings.json".text = builtins.toJSON {
    attribution = import ../../../home/modules/claude-code/attribution.nix;
    env = {
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
      CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1";
      CLAUDE_CODE_SUBPROCESS_ENV_SCRUB = "1";
    };
  };
  # Enforce policy for every user, including clanker and T3's app-server, even
  # with a different CODEX_HOME or conflicting project, user or CLI settings.
  # https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/config/src/loader/README.md#L26-L35
  environment.etc."codex/managed_config.toml".source = toml.generate "codex-managed.toml" (
    codexPolicy.settings
    // {
      shell_environment_policy = {
        "inherit" = "all";
        ignore_default_excludes = false;
      };
    }
  );

  # The daemon consults requirements.toml separately from the CLI config.
  # https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/app-server-daemon/src/update_policy.rs
  environment.etc."codex/requirements.toml".source = toml.generate "codex-requirements.toml" {
    features.daemon_updates = codexPolicy.autoUpdates;
  };

  # Tailnet access. `just flowdora clanker-tailscale-join` joins the box and makes the HTTPS
  # route to the T3 server.
  services.tailscale.enable = true;
  services.tailscale.disableUpstreamLogging = true;

  # No firewall port is opened for Tailscale Serve, and none is needed. tailscaled takes
  # tailnet TCP to a Serve port into its own userspace stack and never writes those
  # packets to tailscale0, so the firewall of the box never sees them:
  # https://github.com/tailscale/tailscale/blob/v1.104.6/wgengine/netstack/netstack.go#L1281-L1306
  # https://github.com/tailscale/tailscale/blob/v1.104.6/wgengine/netstack/netstack.go#L1472-L1513
  # The certificate comes by ACME DNS-01 through the Tailscale control server, so there
  # is no inbound port 80 either:
  # https://github.com/tailscale/tailscale/blob/v1.104.6/feature/acme/cert.go#L258-L261

  # The T3 server, as the agent user. T3's own installer (`t3 up`) writes a systemd user
  # unit; this is a system unit so that NixOS declares it.
  # Its settings follow the unit that T3 generates:
  #   https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/apps/server/src/cloud/bootService.ts#L109-L150
  # No --tailscale-serve: T3 would then try to make the route itself, which fails
  # without the operator right, and remove it when it stops:
  # https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/apps/server/src/server.ts#L1046-L1183
  # No PATH is set here: T3 takes PATH from the login shell of the user:
  #   https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/apps/server/src/os-jank.ts#L97-L127
  # T3 puts each agent in a memory-limited group under the user's systemd manager, which it
  # finds through XDG_RUNTIME_DIR:
  #   https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/apps/server/src/process/agentScope.ts#L165-L187
  systemd.services.t3-server = {
    description = "T3 Code server";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "network-online.target"
      "user@${toString config.users.users.clanker.uid}.service"
    ];
    after = [
      "network-online.target"
      "user@${toString config.users.users.clanker.uid}.service"
    ];
    environment =
      telemetryOff
      // t3TelemetryOff
      // {
        XDG_RUNTIME_DIR = "/run/user/${toString config.users.users.clanker.uid}";
      };
    serviceConfig = {
      User = "clanker";
      WorkingDirectory = "/home/clanker";
      # Listens on the box itself only; Tailscale Serve forwards to it. The port is fixed
      # because the route that clanker-tailscale-join makes points to it.
      ExecStart = "${t3-server}/bin/t3 serve --host 127.0.0.1 --port ${toString t3Port}";
      # Agents that get no group of their own run in the control group of this unit; with
      # OOMPolicy=stop, the unit would stop when one of them is killed for memory use.
      OOMPolicy = "continue";
      KillMode = "mixed";
      Restart = "always";
      RestartSec = 5;
    };
  };

  # Keeps the box in line with the repo. JsFlowdora publishes a committed copy of this
  # repo into a folder that Incus mounts read-only at ${hostShare}
  # (`just flowdora clanker-publish`). At boot, and whenever the host runs
  # `just flowdora clanker-update`, the box asks Incus for its own instance name and
  # switches to nixosConfigurations.<that name>, which its file in boxes/ declares.
  # Without such a file, or when the build fails, the running system stays untouched.
  systemd.services.clanker-apply = {
    description = "Apply this box's NixOS configuration from the host's published copy";
    # Enabled like any boot service, but ordered after multi-user.target so that it
    # runs once the boot has finished and nothing in the boot waits for it. Run as a
    # step of the boot itself, the switch below hung part-way through.
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "incus-agent.service" # mounts the share and provides /dev/incus/sock
      "multi-user.target"
    ];
    # The switch this unit performs must not stop or restart the unit itself.
    restartIfChanged = false;
    unitConfig.X-StopOnRemoval = false;
    serviceConfig.Type = "oneshot";
    environment = config.nix.envVars // {
      HOME = "/root";
    };
    path = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gnused
      pkgs.gnutar
      pkgs.xz.bin
      pkgs.gzip
      pkgs.gitMinimal
      pkgs.util-linux # runuser
      config.nix.package.out
      config.system.build.nixos-rebuild
    ];
    script = ''
      share=${hostShare}
      # The Incus agent mounts the share shortly after it starts.
      for _ in $(seq 60); do
        [ -e "$share/revision" ] && break
        sleep 1
      done
      if [ ! -e "$share/revision" ]; then
        echo "Nothing published at $share; leaving the system as it is."
        exit 0
      fi

      name="$(curl -fsS --max-time 20 --unix-socket /dev/incus/sock http://incus/1.0/meta-data \
        | sed -n 's/^local-hostname: //p')"
      if [[ ! "$name" =~ ^[A-Za-z0-9-]+$ ]]; then
        echo "Could not read this box's instance name from Incus." >&2
        exit 1
      fi

      # Skip the evaluation, which takes a minute, when this revision is already applied.
      revision="$(cat "$share/revision")"
      applied=/var/lib/clanker-apply/applied
      if [ "$(cat "$applied" 2>/dev/null)" = "$name $revision" ]; then
        echo "$name already runs revision $revision."
        exit 0
      fi

      flake="path:$share/dotfiles"
      if [ "$(nix eval "$flake#nixosConfigurations" --apply "c: c ? \"$name\"")" != true ]; then
        echo "$name has no file in hosts/vms/clanker-boxes/boxes/; leaving the system as it is." >&2
        exit 1
      fi
      echo "Applying $name at revision $revision..."

      # Clean up by count, not by age: a box may be switched off for months. Keep the
      # running system plus a few to roll back to (five in all once the new one is
      # added); doing this before the switch also drops their boot-menu entries.
      nix-env --profile /nix/var/nix/profiles/system --delete-generations +4
      runuser -u clanker -- nix-env --delete-generations +4 \
        --profile /home/clanker/.local/state/nix/profiles/home-manager || true

      nixos-rebuild switch --flake "$flake#$name"

      # Frees what only the dropped systems needed. It also removes anything else in
      # the store that nothing points at, such as packages fetched by `nix shell`.
      nix-store --gc
      mkdir -p "$(dirname "$applied")"
      echo "$name $revision" > "$applied"
    '';
  };

  # The Incus image module turns sshd on; the host uses `incus exec` instead.
  services.openssh.enable = lib.mkForce false;
  # No inbound port is open on the box's own network. The tailnet policy decides what
  # may reach the box over the tailnet.
  networking.firewall.enable = true;
}
