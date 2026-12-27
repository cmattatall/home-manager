alias hm='home-manager'

hm_pull() {
    local config_file="$HOME/home.nix"
    local repository_url="https://github.com/cmattatall/home-manager.git"
    local private_token_flake="github:cmattatall/home-manager-private"
    local private_ssh_flake="git+ssh://git@github.com/cmattatall/home-manager-private.git?ref=main"
    local public_pin_pattern='^[[:space:]]*\+ "\?rev=[0-9a-f]{40}"$'
    local private_pin_pattern='^[[:space:]]*\+ "(/|&rev=)[0-9a-f]{40}"$'
    local private_flake_pattern='"[^"]*cmattatall/home-manager-private[^"]*"'
    local remote_reference latest_revision updated_config
    local private_flake private_pin latest_private_revision
    local -a pin_updates

    if [ ! -f "$config_file" ] || [ -L "$config_file" ]; then
        printf 'hm_pull: expected a regular, unmanaged %s; use the local installer for a checkout\n' "$config_file" >&2
        return 1
    fi
    if ! remote_reference=$(git ls-remote --exit-code "$repository_url" refs/heads/main); then
        printf 'hm_pull: could not read main from %s\n' "$repository_url" >&2
        return 1
    fi
    latest_revision=$(printf '%s\n' "$remote_reference" | cut -f1)
    if ! [[ "$latest_revision" =~ ^[0-9a-f]{40}$ ]]; then
        printf 'hm_pull: main did not resolve to a valid commit SHA\n' >&2
        return 1
    fi
    _hm_pull_require_single_pin "$config_file" public "$public_pin_pattern" || return 1
    pin_updates=(-e "\\%$public_pin_pattern%s/[0-9a-f]{40}/$latest_revision/")

    if grep -Eq "$private_flake_pattern" "$config_file"; then
        _hm_pull_require_single_pin "$config_file" private "$private_pin_pattern" || return 1
        if latest_private_revision=$(_hm_pull_resolve_flake_revision "$private_token_flake"); then
            private_flake=$private_token_flake
            private_pin="/$latest_private_revision"
        else
            printf "hm_pull: could not read %s with this machine's GitHub token; trying SSH\n" "$private_token_flake" >&2
            if ! latest_private_revision=$(_hm_pull_resolve_flake_revision "$private_ssh_flake"); then
                printf 'hm_pull: could not read the private flake with a GitHub token or SSH; run nix-github-auth to save a token, or reconnect with ssh -A\n' >&2
                return 1
            fi
            private_flake=$private_ssh_flake
            private_pin="\\&rev=$latest_private_revision" # Unescaped, sed expands & to the matched text.
        fi

        if ! [[ "$latest_private_revision" =~ ^[0-9a-f]{40}$ ]]; then
            printf 'hm_pull: %s did not resolve to a valid commit SHA\n' "$private_flake" >&2
            return 1
        fi
        pin_updates+=(
            -e "s%$private_flake_pattern%\"$private_flake\"%"
            -e "\\%$private_pin_pattern%s%\"[^\"]*\"%\"$private_pin\"%"
        )
    fi

    if ! updated_config=$(mktemp "$config_file.XXXXXX"); then
        printf 'hm_pull: could not create a temporary configuration\n' >&2
        return 1
    fi
    if ! sed -E "${pin_updates[@]}" "$config_file" > "$updated_config" ||
        ! mv "$updated_config" "$config_file"; then
        rm -f "$updated_config"
        return 1
    fi
    # Keep the new pins after an activation failure so the switch can be retried.
    home-manager switch -b backup -f "$config_file"
}

_hm_pull_require_single_pin() {
    local config_file=$1 pin_name=$2 pin_pattern=$3

    if [ "$(grep -Ec "$pin_pattern" "$config_file")" != 1 ]; then
        printf 'hm_pull: expected exactly one %s revision pin in %s\n' "$pin_name" "$config_file" >&2
        return 1
    fi
}

_hm_pull_resolve_flake_revision() {
    local flake=$1 empty_cache resolve_status

    # With a populated cache, Nix hides failed authentication by reusing an old revision.
    empty_cache=$(mktemp -d) || return 1
    XDG_CACHE_HOME="$empty_cache" nix --extra-experimental-features 'nix-command flakes' \
        eval --impure --raw --expr "(builtins.getFlake \"$flake\").rev"
    resolve_status=$?

    rm -rf "$empty_cache"
    return "$resolve_status"
}

unalias nxd 2>/dev/null || true

nxd() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            -c|--command)
                nix develop "$@"
                return
                ;;
        esac
    done

    # Keep Zsh for Zsh callers; Bash must use Nix's rcfile to retain shellHook state.
    if [ -n "${ZSH_VERSION:-}" ]; then
        nix develop "$@" --command zsh -i
    else
        nix develop "$@"
    fi
}

alias nxdv="nxd --print-build-logs"

nd() {
    local repo_root flake arg
    repo_root="$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null || pwd)"
    if [ -f "$repo_root/nix/flake.nix" ]; then
        flake="path:$repo_root/nix"
        if [ -n "${ZSH_VERSION:-}" ]; then
            for arg in "$@"; do
                case "$arg" in
                    -c|--command) nix develop "$flake" "$@"; return ;;
                esac
            done
            flake="$flake#zsh"
        fi
        nix develop "$flake" "$@"
    else
        nxd "$@"
    fi
}
