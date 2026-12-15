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
│   ├── codex/                   # Signed Linux CLI and shared Codex settings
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

**Clanker boxes:** sandboxed coding-agent VMs on JsFlowdora; see [hosts/vms/clanker-boxes/README.md](hosts/vms/clanker-boxes/README.md)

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
just update-codex     # Update the signed Codex pin for Fedora and the clanker boxes
just update-t3        # Update the pinned T3 Code server used by the clanker boxes
just --list flowdora  # Recipes that only apply to the JsFlowdora machine
just gc               # Run garbage collection
```

### Codex

`just update-codex` selects the latest stable release. Pass a version such as
`just update-codex 0.177.4` to select a specific release. The recipe verifies the
archive against OpenAI's GitHub Actions workflow for that tag and checks the package
metadata before replacing [release.json](pkgs/codex/release.json). Commit the pin,
then run `just switch` and `just flowdora clanker-update` on JsFlowdora. The pin
covers Fedora and the boxes. This repo leaves Codex and its settings alone on macOS.

The CLI and T3's app-server share [one policy](pkgs/codex/settings.nix) that disables
analytics, feedback, OpenTelemetry export, update checks, automatic updates and
automatic daemon startup.

- On Fedora, Home Manager sets the Codex directory to mode `0700` before merging
  the policy into `config.toml` and `app-server-daemon/settings.json`. The directory
  defaults to `~/.codex` and follows Home Manager's XDG location when enabled.
  Both files stay writable. Activation preserves other settings, reformats the
  files and drops comments. Profiles and explicit overrides can change these defaults.
- On the boxes, NixOS enforces the policy for every user through
  `/etc/codex/managed_config.toml` and `/etc/codex/requirements.toml`. This includes
  `clanker` even when T3 selects a different `CODEX_HOME`.

## Stuff to remember

### Brew

Nix-homebrew can install [Homebrew](https://brew.sh/) (if you already installed it though this command and have `autoMigrate` enabled):

```
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

### Youtubers

 - https://www.youtube.com/watch?v=qUmZtC6ts0M


### Other configs

 - Alexander - https://github.com/phelian/dotfiles/
 - Random youtuber - https://github.com/ironicbadger/nix-config
 - Some swedich enterprise dude - https://github.com/HestHub/nixos/blob/main/home/darwin.nix
 - did not read (but likely relevant) - https://github.com/wimpysworld/nix-config
 - another i did not read - https://github.com/shayne/nixos-config/tree/main
 - yet another i did not read - https://github.com/mitchellh/nixos-config
