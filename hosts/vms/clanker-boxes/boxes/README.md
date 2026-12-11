# Named boxes

Each `<name>.nix` file in this folder declares one box called `<name>`.

- The file is a NixOS module. The box starts from `../base.nix` and the file changes only what this box needs.
- The box gets `<name>` as its host name. Use only letters, digits and `-`.
- Every clanker box has a file here. The recipes refuse a name that has no file.
- The recipes act only on an Incus VM with the `clanker-box` profile, which `clanker-create` gives every box. Do not give a box the name of another Incus instance, and do not give that profile to other instances.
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

To create the box, commit the file. Then run `just flowdora clanker-publish` and `just flowdora clanker-create robot1`.

To change the resources of a box that exists, commit the change and run `just flowdora clanker-resources robot1`.
