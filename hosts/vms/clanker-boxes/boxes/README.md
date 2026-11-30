# Named boxes

Each `<name>.nix` file in this folder declares one box called `<name>`.

- The file is a NixOS module. The box starts from `../base.nix` and the file changes only what this box needs.
- The box gets `<name>` as its host name. Use only letters, digits and `-`.
- A box that has no file here uses the base configuration.
- `clanker.resources` sets the CPUs, memory and disk of the box. The defaults are in `../resources.nix`: 4 CPUs, 8GiB memory, 50GiB disk.

Example, `robot1.nix`:

```nix
{ pkgs, ... }:
{
  clanker.resources = {
    cpus = 8;
    memoryGiB = 16;
  };
  environment.systemPackages = [ pkgs.go ];
}
```

To start the box, commit the file. Then run `just flowdora clanker-publish` and `just flowdora clanker-launch robot1`.

To change the resources of a box that exists, commit the change and run `just flowdora clanker-resources robot1`.
