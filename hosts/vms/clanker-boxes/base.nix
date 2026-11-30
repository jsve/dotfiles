# clanker-boxes-base: the shared NixOS guest for sandboxed coding-agent VMs.
# Built into an Incus VM image by `just flowdora clanker-image` and run on JsFlowdora.
# Each named box has a file in boxes/ (see boxes/README.md) that builds on this one and
# overrides what it needs, including the CPUs, memory and disk it gets (resources.nix).
# Every box rebuilds itself from the copy of this repo that the host publishes into it
# (see clanker-apply below), so the image only has to be good enough to boot and do that.
#
# This repo is public and the Nix store is readable by every user of a machine,
# so nothing secret may be referenced here. Tokens are pushed into a running VM
# from the host (`incus file push`), never built into the image.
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
  # Local port of the T3 server; the Tailscale route points to it.
  t3Port = 3773;
  # Telemetry off. These two are conventions that many tools read, so they are set for
  # every shell and every service in the box.
  telemetryOff = {
    DO_NOT_TRACK = "1";
    OTEL_SDK_DISABLED = "true";
  };
  # T3's own switches, set on the T3 service together with the two above. Its own
  # OpenTelemetry switch wins over the general one:
  # https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/packages/shared/src/otelEnvironment.ts#L254-L310
  # https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/packages/shared/src/otelEnvironment.ts#L345-L362
  # https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/apps/server/src/telemetry/AnalyticsService.ts#L125-L139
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

  # Tailnet access. The box is joined by `just flowdora clanker-tailnet-join`.
  # TODO(verify): no test has run on a box for anything in this section.
  services.tailscale.enable = true;

  # No firewall port is opened for Tailscale Serve, and none is needed. tailscaled takes
  # tailnet TCP to a Serve port into its own userspace stack and never writes those
  # packets to tailscale0, so the firewall of the box never sees them:
  # https://github.com/tailscale/tailscale/blob/v1.104.6/wgengine/netstack/netstack.go#L1281-L1306
  # https://github.com/tailscale/tailscale/blob/v1.104.6/wgengine/netstack/netstack.go#L1472-L1513
  # The certificate comes by ACME DNS-01 through the Tailscale control server, so there
  # is no inbound port 80 either:
  # https://github.com/tailscale/tailscale/blob/v1.104.6/feature/acme/cert.go#L258-L261
  # Read in the source at the version nixpkgs ships here; not yet tested on a box.

  # Makes the HTTPS route from the tailnet to the T3 server. Started by the join recipe
  # as root, so that the agent user needs no Tailscale operator right.
  # TODO(verify): that a route made by root stays after a restart of the box.
  #   Reference: https://tailscale.com/kb/1242/tailscale-serve
  # TODO(verify): that a user who is not root and not operator cannot change Tailscale
  #   (up, login, logout, set, serve). Reference (not pinned to a commit):
  #   https://github.com/tailscale/tailscale/blob/main/ipn/ipnserver/server.go
  # The same route that T3 makes itself with --tailscale-serve:
  # https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/packages/tailscale/src/tailscale.ts#L466-L485
  # TODO(verify): what this does when HTTPS is not enabled on the tailnet. The T3 source
  #   says that `tailscale serve` then exits 0 having done nothing, or waits for input.
  systemd.services.clanker-tailnet-serve = {
    description = "Publish the T3 server on the tailnet over HTTPS";
    after = [ "tailscaled.service" ];
    serviceConfig.Type = "oneshot";
    serviceConfig.ExecStart = "${config.services.tailscale.package}/bin/tailscale serve --bg --https=443 http://127.0.0.1:${toString t3Port}";
  };

  # The T3 server, as the agent user. T3's own installer (`t3 up`) writes a systemd user
  # unit; this is a system unit so that NixOS declares it.
  # TODO(verify): every setting below against the unit that T3 generates:
  #   https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/apps/server/src/cloud/bootService.ts#L109-L150
  # No --tailscale-serve: T3 would then try to make the route above itself, which fails
  # without the operator right, and remove it when it stops:
  # https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/apps/server/src/server.ts#L1043-L1180
  # TODO(verify): that T3 accepts the requests that Tailscale Serve forwards to it.
  # TODO(verify): that T3 finds claude, codex and git with no PATH set here. The T3
  #   source suggests that T3 takes PATH from the login shell of the user:
  #   https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/apps/server/src/os-jank.ts#L73-L103
  # TODO(verify): T3's memory-limited group for agents is off in this unit (it needs a
  #   user session). Decide if that is acceptable:
  #   https://github.com/pingdotgg/t3code/blob/ca81b7b97a1c4b91e5ac25768d0f6629f37732fd/apps/server/src/process/agentScope.ts#L160-L182
  systemd.services.t3-server = {
    description = "T3 Code server";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    # TODO(verify): with this, a configuration update does not restart the server and
    # the agent sessions under it.
    restartIfChanged = false;
    environment = telemetryOff // t3TelemetryOff;
    serviceConfig = {
      User = "clanker";
      WorkingDirectory = "/home/clanker";
      # Listens on the box itself only; Tailscale Serve forwards to it. The port is fixed
      # because the Tailscale route above points to it.
      ExecStart = "${t3-server}/bin/t3 serve --host 127.0.0.1 --port ${toString t3Port}";
      # TODO(verify): copied from the T3 unit. Agents run in the control group of this
      # unit; the T3 source says that OOMPolicy=stop would stop the unit when one of
      # them is killed for memory use.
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
