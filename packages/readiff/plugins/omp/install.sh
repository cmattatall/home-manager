#!/usr/bin/env bash
# The editor and CLI are installed with Nix/Home Manager.
set -euo pipefail
export LC_ALL=C # Byte-wise [a-z] ranges in the profile check.

case "${1:-}" in
    --help|-h)
        echo "Usage: $0"
        echo "Installs rediff, desloppify, and the stacked-prs skill (default ~/.omp/agent);"
        echo "honors OMP_PROFILE/PI_PROFILE, PI_CONFIG_DIR, and PI_CODING_AGENT_DIR like omp 18.4.4."
        echo "Never starts or restarts omp."
        exit 0 ;;
esac
if [ "$#" -ne 0 ]; then echo "Unexpected argument: $1" >&2; exit 2; fi

source_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
home="${HOME:?HOME must be set}"
# Mirror @oh-my-pi/pi-utils dirs.ts: the config root is $HOME/${PI_CONFIG_DIR:-.omp}; a named profile
# (OMP_PROFILE wins even when empty, else PI_PROFILE) owns <root>/profiles/<name>/agent and ignores
# PI_CODING_AGENT_DIR; otherwise a nonempty PI_CODING_AGENT_DIR is the agent dir (path.resolve, no ~).
config_root="$home/${PI_CONFIG_DIR:-.omp}"
if [ "${OMP_PROFILE+set}" = set ]; then profile="$OMP_PROFILE"; else profile="${PI_PROFILE:-}"; fi
profile="${profile#"${profile%%[![:space:]]*}"}"
profile="${profile%"${profile##*[![:space:]]}"}"
[ "$profile" = default ] && profile=''
if [ -n "$profile" ]; then
    # Same rules as normalizeProfileName (names are lowercase, so the reserved check needs no case folding).
    if ! [[ "$profile" =~ ^[a-z0-9][a-z0-9._-]{0,63}$ ]] || [[ "$profile" == *. ]] ||
        [[ "$profile" =~ ^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$ ]]; then
        echo "Invalid OMP profile \"$profile\"; omp would refuse it too." >&2
        exit 2
    fi
    agent_dir="$config_root/profiles/$profile/agent"
elif [ -n "${PI_CODING_AGENT_DIR:-}" ]; then
    case "$PI_CODING_AGENT_DIR" in
        /*) agent_dir="$PI_CODING_AGENT_DIR" ;;
        *) agent_dir="$PWD/$PI_CODING_AGENT_DIR" ;;
    esac
else
    agent_dir="$config_root/agent"
fi
destination_dir="$agent_dir/extensions"
shared_dir="$agent_dir/shared"
skill_dir="$agent_dir/skills/stacked-prs"

for path in \
    "$destination_dir/rediff.ts" "$destination_dir/desloppify.ts" \
    "$shared_dir/desloppify.ts" "$shared_dir/branch-split.ts" \
    "$skill_dir/SKILL.md"; do
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
        echo "Refusing to replace a symlink or non-file: $path (use Home Manager if it owns this file)." >&2
        exit 1
    fi
done
for directory in "$shared_dir" "$skill_dir"; do
    if [ -L "$directory" ] || { [ -e "$directory" ] && [ ! -d "$directory" ]; }; then
        echo "Refusing to replace a symlink or non-directory: $directory (use Home Manager if it owns this directory)." >&2
        exit 1
    fi
done

mkdir -p "$destination_dir"
temporary=$(mktemp -d "$destination_dir/.rediff-install.XXXXXX")
trap 'rm -rf "$temporary"' EXIT
for name in rediff desloppify; do
    cp "$source_dir/$name.ts" "$temporary/$name.ts"
    chmod 644 "$temporary/$name.ts"
done
for name in desloppify branch-split; do
    cp "$source_dir/../shared/$name.ts" "$temporary/shared-$name.ts"
    chmod 644 "$temporary/shared-$name.ts"
done
cp "$source_dir/../amp/skills/stacked-prs/SKILL.md" "$temporary/SKILL.md"
chmod 644 "$temporary/SKILL.md"

mkdir -p "$shared_dir" "$skill_dir"
for name in desloppify branch-split; do
    mv -f "$temporary/shared-$name.ts" "$shared_dir/$name.ts"
done
mv -f "$temporary/SKILL.md" "$skill_dir/SKILL.md"
for name in rediff desloppify; do
    mv -f "$temporary/$name.ts" "$destination_dir/$name.ts"
    printf 'Installed %s\n' "$destination_dir/$name.ts"
done
printf 'Installed %s\n' "$skill_dir/SKILL.md"
printf 'omp loads extensions at startup: run /restart in open omp sessions (or start omp),\n'
printf 'then run :harness connect omp in rediff.\n'
printf 'No other extensions were changed. omp was not started or restarted.\n'
