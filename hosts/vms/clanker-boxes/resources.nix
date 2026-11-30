# How much of JsFlowdora a box may use. These options change nothing inside the guest:
# the host reads them with `nix eval` and hands them to Incus when it launches or
# updates the box (`just flowdora clanker-launch`, `clanker-update`). The defaults are
# what every box gets; a file in boxes/ overrides any of them for its own box, e.g.
#   clanker.resources.memoryGiB = 16;
{ lib, ... }:
{
  options.clanker.resources = {
    cpus = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "Number of virtual CPUs (Incus limits.cpu).";
    };
    memoryGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8;
      description = "Memory in GiB (Incus limits.memory).";
    };
    diskGiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 50;
      description = "Size of the root disk in GiB. It can only grow; Incus refuses to shrink a disk.";
    };
  };
}
