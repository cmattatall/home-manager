{ inputs, ... }:
let
  version = "0.0.1798560054-gadc556";
  releases = {
    x86_64-linux = {
      platform = "linux-x64-baseline";
      hash = "sha256-s/fCBOzvB6c1nFtFmUi2BUd2iZSwPxaePpudrk1ncW4=";
    };
    aarch64-linux = {
      platform = "linux-arm64";
      hash = "sha256-noakdPuHZIwMa3PuGhsWSa/SUr8kTqAqcp1Zi7vsddc=";
    };
    aarch64-darwin = {
      platform = "darwin-arm64";
      hash = "sha256-cgX0sfq3B855PBIPSLlGsimRCF7+y6cVAjnmIvx2YVA=";
    };
  };
in
{
  flake.modules.homeManager.default =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      # Upstream publishes several releases a day, so Nixpkgs lags behind.
      nixpkgs.overlays = [
        (
          _: prev:
          let
            system = prev.stdenv.hostPlatform.system;
            release = releases.${system};
            unstable = import inputs.nixpkgs-unstable {
              inherit system;
              config.allowUnfreePredicate = pkg: lib.getName pkg == "amp-cli";
            };
          in
          lib.optionalAttrs (releases ? ${system}) {
            amp-cli = unstable.amp-cli.overrideAttrs {
              inherit version;
              src = prev.fetchurl {
                url = "https://static.ampcode.com/cli/${version}/amp-${release.platform}.gz";
                inherit (release) hash;
              };
            };
          }
        )
      ];

      home.file.".config/amp/plugins/readiff.ts" = {
        source = "${../packages/readiff/plugins}/amp/readiff.ts";
        force = true;
      };
      home.file.".config/agents/skills/stacked-prs" = {
        source = ../packages/readiff/plugins/amp/skills/stacked-prs;
        force = true;
      };
      home.file.".config/agents/skills/selfdocumenting" = {
        source = ../packages/readiff/plugins/amp/skills/selfdocumenting;
        force = true;
      };
      home.file.".config/amp/plugins/desloppify.ts" = {
        source = "${../packages/readiff/plugins}/amp/desloppify.ts";
        force = true;
      };
      home.file.".config/amp/shared" = {
        source = ../packages/readiff/plugins/shared;
        force = true;
      };

      # Merge only these keys: Amp must retain a writable, machine-local settings file.
      home.activation.ampKeymap = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${pkgs.python3}/bin/python3 ${../scripts/configure-amp-keymap.py} \
          ${lib.escapeShellArg "${config.home.homeDirectory}/.config/amp/settings.json"} \
          ${lib.escapeShellArg (
            builtins.toJSON {
              "thread.interrupt" = [
                "ctrl+l"
                "esc esc"
              ];
            }
          )}
      '';
    };
}
