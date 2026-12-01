# NIX and .files

## Initial Setup (or use bootstrap if just is installed)

Install [determinate nix](https://github.com/DeterminateSystems/nix-installer?tab=readme-ov-file)

This probably says:

```
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
```

> [!CAUTION]
> If you want to proceed with nix-darwin after installing Nix: Please be prepared to answer with “no” when the determinate installer asks if you want to install Determinate Nix. As of today, Determinate Nix does not work well in combination with nix-darwin. For more information please refer to the nix-darwin README.


> [!NOTE]
> If you are making changes to plists, make sure that terminal has full disk access in System Preferences -> Security & Privacy -> Privacy -> Full Disk Access

Use nix to build nix (we need just for that):

```
nix --extra-experimental-features 'nix-command flakes' run nixpkgs#just -- switch
```

or:

```
nix-shell -p just
just build
```

## Repository Structure

This repository manages system and user configurations across macOS (via nix-darwin) and Linux (via standalone home-manager on Fedora). The structure is designed to share common configurations while allowing platform-specific customizations.

### Directory Layout

```
├── flake.nix                    # Main flake configuration defining systems
├── justfile                     # Task runner with build, switch, and utility commands
├── lib/
│   └── helpers.nix              # mkDarwin and mkLinux functions for system configs
├── pkgs/
│   └── t3-server/               # T3 Code headless server, pinned to an upstream release
├── hosts/
│   ├── common/
│   │   ├── system-packages-list.nix  # Shared package list (system-level on darwin/nixos, user-level on fedora)
│   │   ├── system-packages.nix       # Wrapper for environment.systemPackages (darwin/nixos only)
│   │   ├── darwin-system.nix         # nix-darwin specific system config (homebrew, system settings)
│   │   └── darwin-dock.nix           # Default dock configuration for darwin
│   ├── darwin/
│   │   └── <hostname>/               # Host-specific darwin overrides
│   ├── linux/
│   │   └── <hostname>/               # Host-specific linux overrides (JsFlowdora also has its own justfile)
│   └── vms/
│       └── clanker-boxes/            # NixOS guests for sandboxed coding agents, plus their Incus and firewall setup
└── home/
    ├── core.nix                 # Shell setup and CLI tools for every machine, including the clanker-box VMs
    ├── common.nix               # Shared home-manager config for my own machines (imports core.nix)
    ├── darwin-common.nix        # Darwin-specific home-manager config
    ├── linux-common.nix         # Linux-specific home-manager config (imports system-packages-list)
    └── modules/
        ├── direnv.nix
        ├── vscode.nix
        └── zsh.nix
```

### How It Works

**macOS (nix-darwin):**
- System-level packages via `environment.systemPackages` (from `system-packages-list.nix`)
- System configuration (homebrew, system settings) in `darwin-system.nix`
- User packages and programs in `home/common.nix`
- Uses nix-darwin integration for seamless system/user management

**Linux/Fedora (standalone home-manager):**
- No system-level package management (no `environment.systemPackages`)
- Imports `system-packages-list.nix` into `home.packages` (user-level installation)
- Requires explicit PATH setup via `systemd.user.sessionVariables`
- Everything managed at user-level through home-manager

**Clanker boxes (sandboxed coding-agent VMs on JsFlowdora):**
- NixOS guests built from `hosts/vms/clanker-boxes/base.nix` and run as Incus VMs
- A guest can reach the public internet and nothing on the host, LAN or other guests; this is enforced twice, by an Incus network ACL and by firewalld
- Managed with `just flowdora clanker-host-setup`, `clanker-image`, `clanker-launch <name>`, `clanker-publish`, `clanker-update [name]` and `clanker-resources [name]`
- `clanker-tailscale-up [name]` joins boxes to the tailnet as tagged devices and routes HTTPS to their T3 server, and `clanker-t3-pair <name>` prints a link that pairs the T3 app with a box (not tested yet; see the TODO comments at both)
- JsFlowdora builds one starter image. After that each box rebuilds itself, at boot and on `clanker-update`, from a committed copy of this repo that `clanker-publish` places in a folder mounted read-only into the boxes; boxes never pull from GitHub
- A named box is a file `hosts/vms/clanker-boxes/boxes/<name>.nix` that builds on `base.nix` and overrides what it needs. Every clanker box has such a file; the recipes refuse a name without one and act only on an Incus VM with the `clanker-box` profile, which `clanker-launch` gives every box
- Every box gets 4 CPUs, 8GiB memory and a 50GiB disk unless its file sets `clanker.resources` (`resources.nix`); the host reads these with `nix eval` and gives them to Incus at `clanker-launch`, `clanker-update` and `clanker-resources`
- Guests import `home/core.nix`, so anything added there lands in every agent VM
- Secrets never go in this repo or in anything the flake reads

**Shared Configuration:**
- `system-packages-list.nix` defines packages once, used differently per platform
- `home/common.nix` contains cross-platform user configuration
- Platform-specific configs in `darwin-common.nix` and `linux-common.nix`

### Key Commands

```bash
just build            # Build configuration without switching
just switch           # Build and activate configuration
just update           # Update flake inputs
just update-claude    # Update only Claude Code (Linux) to the newest signed release
just update-t3        # Update the pinned T3 Code server used by the clanker boxes
just --list flowdora  # Recipes that only apply to the JsFlowdora machine
just gc               # Run garbage collection
```

## Stuff to remember

### Brew

Nix-homebrew can install [Homebrew](https://brew.sh/) (if you already installed it though this command and have `autoMigrate` enabled):

```
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

### T3 Code app on the Mac

The app has no setting for telemetry. A [managed policy](https://github.com/pingdotgg/t3code/blob/bc0f04da94f64b5e487c598761a43b4cf06b2ac9/docs/user/managed-policy.md) turns it off, together with the app's own updates and T3 Connect (T3's cloud relay):

```bash
sudo mkdir -p "/Library/Application Support/T3Code"
sudo tee "/Library/Application Support/T3Code/policy.json" >/dev/null <<'EOF'
{
  "schemaVersion": 1,
  "organization": "Personal",
  "limits": {
    "telemetry": false,
    "connect": false,
    "updates": { "mode": "off" }
  }
}
EOF
```

- T3 reads the policy only at startup, so restart the app after a change
- To see that it applies: Settings → Sharing & access shows T3 Connect as disabled, with a tooltip saying the policy prevents it. The app shows no sign of the telemetry setting
- T3 does not start if the policy is invalid; delete the file to undo it
- With updates off, the app never updates itself; install newer releases yourself
- To add a box: run `just flowdora clanker-t3-pair <name>` and paste the link in Settings → Environments → Add environment → Remote link

### Youtubers

 - https://www.youtube.com/watch?v=qUmZtC6ts0M


### Other configs

 - Alexander - https://github.com/phelian/dotfiles/
 - Random youtuber - https://github.com/ironicbadger/nix-config
 - Some swedich enterprise dude - https://github.com/HestHub/nixos/blob/main/home/darwin.nix
 - did not read (but likely relevant) - https://github.com/wimpysworld/nix-config
 - another i did not read - https://github.com/shayne/nixos-config/tree/main
 - yet another i did not read - https://github.com/mitchellh/nixos-config