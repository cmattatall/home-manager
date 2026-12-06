use_github_flake() {
    local flake_status=0

    use flake "$@" || flake_status=$?
    if [[ "$flake_status" -ne 0 || "${NIX_DIRENV_DID_FALLBACK:-}" == 1 ]]; then
        log_error "Nix environment refresh failed. See the error above."
        log_error "For GitHub authentication errors, run: nix-github-auth && direnv reload"
        log_error "If gh's token has expired, run 'gh auth login --hostname github.com' first."
    fi

    return "$flake_status"
}
