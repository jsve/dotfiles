# Clanker boxes

Sandboxed coding-agent VMs on JsFlowdora.

- NixOS guests built from `base.nix` and run as Incus VMs
- A guest can reach the public internet and nothing on the host, LAN or other guests; this is enforced twice, by an Incus network ACL and by firewalld
- Managed with `just flowdora clanker-host-setup`, `clanker-image`, `clanker-create <name>`, `clanker-start [name]`, `clanker-stop [name]`, `clanker-publish`, `clanker-update [name]`, `clanker-resources [name]` and `clanker-check [name]`
- `clanker-tailscale-join [name]` joins boxes to the tailnet as tagged devices and routes HTTPS to their T3 server; `clanker-t3-pair <name>` prints a link that pairs the T3 app with a box
- Boxes shut down cleanly with JsFlowdora and do not start when it boots; `clanker-start` without a name starts the boxes that ran when it shut down
- `clanker-service-login <name> <claude|codex>` signs an agent in on a box: open the page it prints and enter the code as it asks. Codex uses device code sign-in, which must be turned on in the ChatGPT security settings; `clanker-service-logout <name> <services>` signs a box out of a comma-separated list of `claude`, `codex`, `t3` and `tailscale`
- T3 sees a new Claude sign-in only after the box restarts (`clanker-stop`, then `clanker-start`)
- Each box has its own agent sign-ins; never copy them between boxes
- `clanker-service-logout` runs in the box, so it only helps on a box you trust. For a box that may be compromised, sign out all devices in the Claude and ChatGPT account settings, and remove the box in the Tailscale admin console
- JsFlowdora builds one starter image. After that each box rebuilds itself, at boot and on `clanker-update`, from a committed copy of this repo that `clanker-publish` places in a folder mounted read-only into the boxes; boxes never pull from GitHub
- Each box is a file in `boxes/`; see [boxes/README.md](boxes/README.md)
- Guests import `home/core.nix`, so anything added there lands in every agent VM
- Secrets never go in this repo or in anything the flake reads

## T3 Code app on the Mac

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
