# Shell functions for the clanker recipes in ../justfile, which load this file with `source`.
# The clankers are the files in hosts/vms/clanker-boxes/boxes/, and nothing else.
# shellcheck shell=bash

# Evaluates an expression on the nixosConfigurations of the published copy of this repo.
# The host reads that copy, not this checkout, so it acts on what the boxes apply.
clanker_eval() {
  local flake=/var/lib/clanker-boxes/share/dotfiles
  if [ ! -e "$flake/flake.nix" ]; then
    echo "Error: nothing is published yet. Run: just flowdora clanker-publish" >&2
    return 1
  fi
  nix --extra-experimental-features 'nix-command flakes' eval --raw \
    "path:$flake#nixosConfigurations" --apply "$1"
}

# Prints the names of the declared boxes.
declared_boxes() {
  clanker_eval 'c: toString (builtins.filter (n: n != "clanker-boxes-base") (builtins.attrNames c))'
}

# Usage: select_boxes [name] [running]
# Prints the boxes to act on: the given one, or each declared box that exists in Incus.
# With `running`, only those that run. It fails when a declared name belongs to an
# instance that is not a VM with the clanker-box profile.
select_boxes() {
  local want="${1:-}" running="${2:-}" declared instances n kind status
  if [[ -n "$want" && ! "$want" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "Error: '$want' is not a valid box name (letters, digits and '-')." >&2
    return 1
  fi
  declared="$(declared_boxes)" || return 1
  if [ -n "$want" ]; then
    if [[ " $declared " != *" $want "* ]]; then
      echo "Error: $want has no file in hosts/vms/clanker-boxes/boxes/." >&2
      return 1
    fi
    declared="$want"
  fi
  # One line for each Incus instance: its name, clanker or other, and its status.
  # Incus's own records of the instances, not state reported from inside them.
  instances="$(sudo incus query '/1.0/instances?recursion=1' | jq -r '.[] | [.name,
    (if .type == "virtual-machine" and (.profiles | index("clanker-box")) != null
      then "clanker" else "other" end), .status] | @tsv')" || return 1
  for n in $declared; do
    read -r _ kind status <<<"$(awk -F'\t' -v n="$n" '$1 == n' <<<"$instances")"
    if [ -z "$kind" ]; then
      echo "$n is not created; skipped. Create it with: just flowdora clanker-create $n" >&2
      [ -z "$want" ] || return 1
    elif [ "$kind" != clanker ]; then
      echo "Error: the Incus instance $n is not a VM with the clanker-box profile. Rename the box file or the instance." >&2
      return 1
    elif [ -z "$running" ] || [ "$status" = Running ]; then
      echo "$n"
    fi
  done
}

# Prints the CPUs, GiB of memory and GiB of disk that the file of the box declares.
box_resources() {
  # The name goes into a Nix expression, so allow nothing else.
  if [[ ! "$1" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "Error: '$1' is not a valid box name (letters, digits and '-')." >&2
    return 1
  fi
  clanker_eval "c: let r = c.\"$1\".config.clanker.resources;
    in \"\${toString r.cpus} \${toString r.memoryGiB} \${toString r.diskGiB}\""
}

# Prints the given box if it runs, and fails otherwise.
running_box() {
  local n
  if [[ ! "${1:-}" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "Error: give the name of a box (letters, digits and '-')." >&2
    return 1
  fi
  n="$(select_boxes "$1" running)" || return 1
  if [ -z "$n" ]; then
    echo "Error: $1 does not run. Start it first." >&2
    return 1
  fi
  echo "$n"
}

# Plain text only, so box output cannot control this terminal. Colour codes go first,
# so that text around them stays readable.
printable() { LC_ALL=C sed -u 's|\x1b\[[0-?]*[ -/]*[@-~]||g' | LC_ALL=C tr -cd '\11\12\40-\176'; }

# Text with Unicode kept but control characters removed, for output that needs Unicode.
no_controls() { LC_ALL=C sed -u $'s/[\x01-\x08\x0b-\x1f\x7f]//g; s/\xc2[\x80-\x9f]//g'; }

# Usage: as_agent <box> <program> [args...]
# Runs a program as the agent user, in its home, with the system environment but none of
# the user's shell startup files. Give the program by its full path. No keystrokes for the box.
as_agent() {
  local box="$1" bin=/run/current-system/sw/bin
  shift
  sudo incus exec -n -T --cwd /home/clanker "$box" -- "$bin/runuser" -u clanker -- \
    "$bin/bash" --noprofile --norc -c '. /etc/set-environment; exec "$@"' _ "$@"
}

# Usage: box_jq <box> <root|agent> <jq filter> <program> [args...]
# Runs a program in the box and applies the jq filter to its output there, so this
# machine never parses data from the box. Prints the result as plain text.
box_jq() {
  local box="$1" user="$2" filter="$3" bin=/run/current-system/sw/bin
  shift 3
  local run=("$bin/bash" -c 'set -o pipefail; "${@:3}" | "$1/jq" -r "$2"' _ "$bin" "$filter" "$@")
  if [ "$user" = agent ]; then
    as_agent "$box" "${run[@]}" 2>/dev/null | printable
  else
    sudo incus exec -n -T "$box" -- "${run[@]}" 2>/dev/null | printable
  fi
}
