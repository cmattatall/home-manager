use_github_flake() {
    local github_token nix_settings access_tokens

    github_token=$(gh auth token --hostname github.com) || return
    nix_settings=$(nix --extra-experimental-features nix-command config show --json) || return
    access_tokens=$(
        printf '%s\n' "$nix_settings" | jq -r '
            .["access-tokens"].value
            | del(.["github.com"])
            | to_entries
            | map("\(.key)=\(.value)")
            | join(" ")
        '
    ) || return

    NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG$'\n'}access-tokens = github.com=$github_token $access_tokens" \
        use flake "$@"
}
