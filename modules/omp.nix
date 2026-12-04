{ inputs, ... }:
{
  perSystem =
    {
      inputs',
      lib,
      pkgs,
      system,
      ...
    }:
    let
      unstable = import inputs.nixpkgs-unstable { inherit system; };
    in
    {
      checks = lib.optionalAttrs (system != "x86_64-darwin") {
        rediff-omp = inputs'.readiff.checks.rediff-omp.overrideAttrs {
          nativeBuildInputs = [
            pkgs.nodejs
            pkgs.python3
            unstable.omp
          ];
        };
      };
    };

  flake.modules.homeManager.default =
    { lib, pkgs, ... }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      unstable = import inputs.nixpkgs-unstable { inherit system; };
    in
    {
      home.packages = lib.optionals (system != "x86_64-darwin") [ unstable.omp ];
      home.file = {
        ".omp/agent/extensions/rediff.ts" = {
          source = "${../packages/readiff/plugins}/omp/rediff.ts";
          force = true;
        };
        ".omp/agent/extensions/desloppify.ts" = {
          source = "${../packages/readiff/plugins}/omp/desloppify.ts";
          force = true;
        };
        ".omp/agent/shared" = {
          source = ../packages/readiff/plugins/shared;
          force = true;
        };
        ".omp/agent/skills/stacked-prs" = {
          source = ../packages/readiff/plugins/amp/skills/stacked-prs;
          force = true;
        };
      };
    };
}
