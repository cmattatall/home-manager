"""Tests for the installer scripts; every external command is mocked."""

import json
import os
import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
INSTALL_NIX = REPO / "scripts" / "install-nix.sh"
INSTALL_HM = REPO / "scripts" / "install-home-manager.sh"

BASH = shutil.which("bash")
REAL_TOOLS = (
    "bash sh env cat mkdir mktemp rm ln chmod dirname basename pwd readlink "
    "grep sed tr cut head tail touch printf test cp ls"
).split()

MOCKS = {
    "id": """
        case "$1" in
          -u) echo "${MOCK_UID:-1000}" ;;
          -un) echo "$MOCK_USER" ;;
          *) exit 2 ;;
        esac
    """,
    "uname": """
        case "$1" in
          -s) echo "$MOCK_OS" ;;
          -m) echo "$MOCK_ARCH" ;;
          *) exit 2 ;;
        esac
    """,
    "sysctl": """
        log sysctl "$@"
        [ -n "${MOCK_ARM64:-}" ] || exit 1
        echo "$MOCK_ARM64"
    """,
    "systemctl": """
        log systemctl "$@"
        [ -z "${MOCK_SYSTEMCTL_FAIL:-}" ] || exit 1
        echo "$MOCK_LOADSTATE"
    """,
    "ssh": """
        log ssh "$@"
        [ -z "${MOCK_SSH_RC:-}" ] || exit "$MOCK_SSH_RC"
        [ "$1" = -T ] || exit 2
        shift
        if [ "$1" = -A ]; then shift; fi
        [ "$1" = -- ] || exit 2
        shift 2
        export MOCK_UID=1000 MOCK_USER=remote-user MOCK_OS=Linux MOCK_ARCH=x86_64
        exec bash -c "$*"
    """,
    "curl": """
        log curl "$@"
        [ -z "${MOCK_CURL_FAIL:-}" ] || exit 22
        out=
        while [ $# -gt 0 ]; do
          case "$1" in -o) out=$2; shift ;; esac
          shift
        done
        cat >"$out" <<'EOF'
        (IFS=$(printf '\\037'); echo "installer$IFS$*") >>"$MOCK_LOG"
        mkdir -p "$HM_INSTALL_SYSROOT/nix/var/nix/profiles/default/bin"
        cp "$MOCK_DIR/nix-impl" "$HM_INSTALL_SYSROOT/nix/var/nix/profiles/default/bin/nix"
        echo "installer stdout noise"
        EOF
    """,
}

NIX_IMPL = """
    case "$1" in
      --version)
        [ -z "${MOCK_NIX_BROKEN:-}" ] || exit 1
        echo "nix (Nix) 2.28.5"
        exit 0 ;;
    esac
    log nix "$0"
    case " $* " in
      *" eval "*)
        if [ -n "${HM_REVISION:-}" ]; then
            [ -z "${MOCK_GENERATE_FAIL:-}" ] || exit 1
            exec "$REAL_NIX" "$@"
        fi
        [ -z "${MOCK_RESOLVE_FAIL:-}" ] || exit 1
        case " $* " in
          *github:cmattatall/home-manager-private*)
            [ -z "${MOCK_TOKEN_REJECTED:-}" ] || exit 1 ;;
        esac
        printf '%s\\n' "$MOCK_REVISION"
        exit 0 ;;
    esac
    printf '%s\\0' "$@" >"$MOCK_DIR/nix-build.args"
    {
      echo "HM_FLAKE_DIR=$HM_FLAKE_DIR"
      echo "HM_PROFILE=$HM_PROFILE"
      echo "HM_USERNAME=$HM_USERNAME"
      echo "HM_HOME=$HM_HOME"
      echo "HM_CONFIG_FILE=$HM_CONFIG_FILE"
      echo "HM_PRIVATE_FLAKE_REF=$HM_PRIVATE_FLAKE_REF"
    } >"$MOCK_DIR/nix-build.env"
    [ -z "${MOCK_BUILD_FAIL:-}" ] || exit 1
    out=
    while [ $# -gt 0 ]; do
      case "$1" in --out-link) out=$2; shift ;; esac
      shift
    done
    ln -s "$MOCK_DIR/store/$MOCK_GENERATION" "$out"
"""

ACTIVATE = """
    log activate "$HOME" "${PATH%%:*}"
    exit "${MOCK_ACTIVATE_RC:-0}"
"""


class Sandbox:
    def __init__(self, root: Path):
        self.root = root
        self.mock = root / "mock"
        self.bin = root / "bin"
        self.sysroot = root / "sysroot"
        self.home = root / "Users dir" / "carl smith"
        self.tmp = root / "tmp"
        for d in (self.mock / "store", self.bin, self.sysroot, self.home, self.tmp):
            d.mkdir(parents=True)
        self.log = self.mock / "log"
        self.log.touch()
        for tool in REAL_TOOLS:
            path = shutil.which(tool)
            if path:
                (self.bin / tool).symlink_to(path)
        for name, body in MOCKS.items():
            self._script(self.bin / name, body)
        self.nix_impl = self.mock / "nix-impl"
        self._script(self.nix_impl, NIX_IMPL)
        for gen in ("gen-a", "gen-b"):
            (self.mock / "store" / gen).mkdir()
            self._script(self.mock / "store" / gen / "activate", ACTIVATE)
        self.env = {
            "PATH": str(self.bin),
            "HOME": str(self.home),
            "TMPDIR": str(self.tmp),
            "HM_INSTALL_SYSROOT": str(self.sysroot),
            "MOCK_DIR": str(self.mock),
            "MOCK_LOG": str(self.log),
            "MOCK_USER": "carl",
            "MOCK_OS": "Linux",
            "MOCK_ARCH": "x86_64",
            "MOCK_LOADSTATE": "not-found",
            "MOCK_GENERATION": "gen-a",
            "MOCK_REVISION": "1234567890abcdef" * 2 + "12345678",
            "REAL_NIX": shutil.which("nix") or "",
        }

    def _script(self, path: Path, body: str):
        prelude = (
            f"#!{BASH}\n"
            'log() { (IFS=$(printf "\\037"); echo "$*") >>"$MOCK_LOG"; }\n'
        )
        path.write_text(prelude + textwrap.dedent(body).lstrip("\n"))
        path.chmod(0o755)

    def put_nix(self, where: Path) -> Path:
        where.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(self.nix_impl, where)
        return where

    def nix_on_path(self) -> Path:
        return self.put_nix(self.bin / "nix")

    def nix_off_path(self) -> Path:
        return self.put_nix(self.sysroot / "nix/var/nix/profiles/default/bin/nix")

    def nixos(self):
        (self.sysroot / "etc").mkdir(exist_ok=True)
        (self.sysroot / "etc" / "NIXOS").touch()

    def set_active(self, gen: str, legacy: bool = False):
        if legacy:
            profiles = self.sysroot / "nix/var/nix/profiles/per-user/carl"
        else:
            profiles = self.home / ".local/state/nix/profiles"
        profiles.mkdir(parents=True)
        (profiles / "home-manager-1-link").symlink_to(self.mock / "store" / gen)
        (profiles / "home-manager").symlink_to("home-manager-1-link")

    def run(self, script: Path, *args: str, **env: str):
        return subprocess.run(
            [str(script), *args],
            env={**self.env, **env},
            capture_output=True,
            text=True,
            timeout=30,
        )

    def calls(self, name: str):
        lines = self.log.read_text().splitlines()
        return [ln.split("\x1f")[1:] for ln in lines if ln.split("\x1f")[0] == name]

    def build_args(self):
        return (self.mock / "nix-build.args").read_text().split("\0")[:-1]

    def build_env(self):
        lines = (self.mock / "nix-build.env").read_text().splitlines()
        return dict(ln.split("=", 1) for ln in lines)


class SandboxTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.sb = Sandbox(Path(self._tmp.name))

    def tearDown(self):
        self._tmp.cleanup()

    def assertOk(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)

    def assertFailed(self, result, needle: str):
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn(needle, result.stderr.lower())


class InstallNixTest(SandboxTest):
    def test_executable(self):
        self.assertTrue(os.access(INSTALL_NIX, os.X_OK))

    def test_refuses_root(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_NIX, MOCK_UID="0")
        self.assertFailed(r, "root")
        self.assertEqual(r.stdout, "")

    def test_reuses_nix_on_path(self):
        nix = self.sb.nix_on_path()
        r = self.sb.run(INSTALL_NIX)
        self.assertOk(r)
        self.assertEqual(r.stdout.strip(), str(nix))
        self.assertEqual(self.sb.calls("curl"), [])

    def test_reuses_nix_on_path_on_nixos(self):
        self.sb.nixos()
        nix = self.sb.nix_on_path()
        r = self.sb.run(INSTALL_NIX)
        self.assertOk(r)
        self.assertEqual(r.stdout.strip(), str(nix))

    def test_discovers_off_path_default_profile(self):
        nix = self.sb.nix_off_path()
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin", MOCK_ARCH="arm64")
        self.assertOk(r)
        self.assertEqual(r.stdout.strip(), str(nix))
        self.assertEqual(self.sb.calls("curl"), [])

    def test_discovers_off_path_user_profile(self):
        nix = self.sb.put_nix(self.sb.home / ".nix-profile/bin/nix")
        r = self.sb.run(INSTALL_NIX)
        self.assertOk(r)
        self.assertEqual(r.stdout.strip(), str(nix))

    def test_discovers_xdg_state_profile(self):
        state = self.sb.home / "custom state"
        nix = self.sb.put_nix(state / "nix/profiles/profile/bin/nix")
        r = self.sb.run(INSTALL_NIX, XDG_STATE_HOME=str(state))
        self.assertOk(r)
        self.assertEqual(r.stdout.strip(), str(nix))

    def test_refuses_broken_nix_on_path(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin", MOCK_NIX_BROKEN="1")
        self.assertFailed(r, "broken")
        self.assertEqual(self.sb.calls("curl"), [])

    def test_refuses_broken_off_path_nix(self):
        self.sb.nix_off_path()
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin", MOCK_NIX_BROKEN="1")
        self.assertFailed(r, "broken")
        self.assertEqual(self.sb.calls("curl"), [])

    def test_refuses_store_without_nix(self):
        (self.sb.sysroot / "nix" / "store").mkdir(parents=True)
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin")
        self.assertFailed(r, "broken")
        self.assertEqual(self.sb.calls("curl"), [])

    def test_refuses_install_on_nixos(self):
        self.sb.nixos()
        r = self.sb.run(INSTALL_NIX)
        self.assertFailed(r, "nixos")
        self.assertEqual(self.sb.calls("curl"), [])

    def test_refuses_install_on_other_linux(self):
        r = self.sb.run(INSTALL_NIX)
        self.assertFailed(r, "macos")
        self.assertEqual(self.sb.calls("curl"), [])

    def test_bootstraps_macos_with_official_daemon_installer(self):
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin", MOCK_ARCH="arm64")
        self.assertOk(r)
        (curl,) = self.sb.calls("curl")
        self.assertIn("https://nixos.org/nix/install", curl)
        self.assertEqual(self.sb.calls("installer"), [["--daemon"]])
        installed = self.sb.sysroot / "nix/var/nix/profiles/default/bin/nix"
        self.assertEqual(r.stdout.strip(), str(installed))
        self.assertEqual(list(self.sb.tmp.iterdir()), [])

    def test_bootstrap_download_failure_propagates(self):
        r = self.sb.run(INSTALL_NIX, MOCK_OS="Darwin", MOCK_CURL_FAIL="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.sb.calls("installer"), [])
        self.assertEqual(r.stdout, "")


class InstallHomeManagerTest(SandboxTest):
    def test_executable(self):
        self.assertTrue(os.access(INSTALL_HM, os.X_OK))

    def test_refuses_root(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_UID="0")
        self.assertFailed(r, "root")
        self.assertFalse((self.sb.mock / "nix-build.args").exists())

    def test_skips_fleet_managed_nixos_node(self):
        self.sb.nixos()
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_LOADSTATE="loaded")
        self.assertOk(r)
        self.assertIn("home-manager-carl.service", r.stdout + r.stderr)
        self.assertIn("managed", (r.stdout + r.stderr).lower())
        (call,) = self.sb.calls("systemctl")
        self.assertIn("home-manager-carl.service", call)
        self.assertEqual(self.sb.calls("nix"), [])
        self.assertEqual(self.sb.calls("activate"), [])

    def test_fleet_detection_failure_fails_closed(self):
        self.sb.nixos()
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_SYSTEMCTL_FAIL="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.sb.calls("nix"), [])
        self.assertEqual(self.sb.calls("activate"), [])

    def test_unmanaged_nixos_node_builds_and_activates(self):
        self.sb.nixos()
        nix = self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM)
        self.assertOk(r)
        env = self.sb.build_env()
        self.assertEqual(env["HM_PROFILE"], "development-node")
        self.assertEqual(env["HM_USERNAME"], "carl")
        self.assertEqual(env["HM_HOME"], str(self.sb.home))
        self.assertEqual(env["HM_FLAKE_DIR"], f"git+file://{REPO}")
        args = self.sb.build_args()
        self.assertEqual(args[0], "--extra-experimental-features")
        self.assertIn("nix-command", args[1])
        self.assertIn("flakes", args[1])
        self.assertIn("build", args)
        self.assertIn("--impure", args)
        expr = args[args.index("--expr") + 1]
        for needle in ("builtins.getFlake", "extendModules", "mkForce",
                       "home.username", "home.homeDirectory", "activationPackage"):
            self.assertIn(needle, expr)
        self.assertEqual(
            self.sb.calls("activate"), [[str(self.sb.home), str(nix.parent)]]
        )
        self.assertEqual(list(self.sb.tmp.iterdir()), [])

    def test_private_adds_the_resolved_private_flake_to_local_and_ssh_installs(self):
        self.sb.nixos()
        self.sb.nix_on_path()
        revision = self.sb.env["MOCK_REVISION"]
        for token_rejected, expected_ref in (
            ("", f"github:cmattatall/home-manager-private/{revision}"),
            ("1", f"git+ssh://git@github.com/cmattatall/home-manager-private.git?ref=main&rev={revision}"),
        ):
            with self.subTest(token_rejected=token_rejected):
                r = self.sb.run(INSTALL_HM, "--private", MOCK_TOKEN_REJECTED=token_rejected)
                self.assertOk(r)
                self.assertEqual(self.sb.build_env()["HM_PRIVATE_FLAKE_REF"], expected_ref)
                self.assertEqual("trying SSH" in r.stderr, bool(token_rejected))

        r = self.sb.run(INSTALL_HM, "--host", "dev-node", "--private", MOCK_RESOLVE_FAIL="1")
        self.assertFailed(r, "ssh-add")
        self.assertEqual(
            self.sb.calls("ssh")[-1],
            ["-T", "-A", "--", "dev-node", "bash -s -- --remote --private"],
        )

    def test_macos_arm64_with_off_path_nix(self):
        nix = self.sb.nix_off_path()
        r = self.sb.run(INSTALL_HM, MOCK_OS="Darwin", MOCK_ARCH="arm64")
        self.assertOk(r)
        self.assertEqual(self.sb.build_env()["HM_PROFILE"], "macbook")
        self.assertEqual(self.sb.calls("nix"), [[str(nix)]])
        self.assertEqual(self.sb.calls("systemctl"), [])
        self.assertEqual(
            self.sb.calls("activate"), [[str(self.sb.home), str(nix.parent)]]
        )

    def test_macos_intel(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_OS="Darwin", MOCK_ARCH="x86_64",
                        MOCK_ARM64="0")
        self.assertOk(r)
        self.assertEqual(self.sb.build_env()["HM_PROFILE"], "macbook-intel")

    def test_macos_rosetta_shell_selects_arm64_profile(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_OS="Darwin", MOCK_ARCH="x86_64",
                        MOCK_ARM64="1")
        self.assertOk(r)
        self.assertEqual(self.sb.build_env()["HM_PROFILE"], "macbook")

    def test_macos_bootstraps_nix_then_activates(self):
        r = self.sb.run(INSTALL_HM, MOCK_OS="Darwin", MOCK_ARCH="arm64")
        self.assertOk(r)
        self.assertEqual(self.sb.calls("installer"), [["--daemon"]])
        self.assertEqual(len(self.sb.calls("activate")), 1)

    def test_unsupported_platform(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_ARCH="aarch64")
        self.assertFailed(r, "unsupported")
        self.assertEqual(self.sb.calls("nix"), [])

    def test_repeated_install_is_noop(self):
        self.sb.nix_on_path()
        self.sb.set_active("gen-a")
        r = self.sb.run(INSTALL_HM)
        self.assertOk(r)
        self.assertIn("already active", (r.stdout + r.stderr).lower())
        self.assertEqual(self.sb.calls("activate"), [])
        self.assertEqual(list(self.sb.tmp.iterdir()), [])

    def test_repeated_install_is_noop_with_legacy_profile(self):
        self.sb.nix_on_path()
        self.sb.set_active("gen-a", legacy=True)
        r = self.sb.run(INSTALL_HM)
        self.assertOk(r)
        self.assertEqual(self.sb.calls("activate"), [])

    def test_modern_profile_takes_precedence_over_stale_legacy_profile(self):
        self.sb.nix_on_path()
        self.sb.set_active("gen-b")
        self.sb.set_active("gen-a", legacy=True)
        r = self.sb.run(INSTALL_HM)
        self.assertOk(r)
        self.assertEqual(len(self.sb.calls("activate")), 1)

    def test_changed_generation_activates(self):
        self.sb.nix_on_path()
        self.sb.set_active("gen-a")
        r = self.sb.run(INSTALL_HM, MOCK_GENERATION="gen-b")
        self.assertOk(r)
        self.assertEqual(len(self.sb.calls("activate")), 1)

    def test_build_failure_propagates(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_BUILD_FAIL="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.sb.calls("activate"), [])
        self.assertEqual(list(self.sb.tmp.iterdir()), [])

    def test_activation_failure_propagates(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_ACTIVATE_RC="3")
        self.assertEqual(r.returncode, 3, r.stderr)

    def test_install_nix_failure_propagates(self):
        self.sb.nix_on_path()
        r = self.sb.run(INSTALL_HM, MOCK_NIX_BROKEN="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.sb.calls("nix"), [])
        self.assertEqual(self.sb.calls("activate"), [])


class SshHomeManagerTest(SandboxTest):
    def test_invalid_arguments_never_connect(self):
        for args in (
            ("--host",),
            ("--host", ""),
            ("--host", "-oProxyCommand=anything"),
            ("--host", "node", "--host", "other"),
            ("--host", "node", "--remote"),
            ("--host", "node", "macbook; touch injected"),
        ):
            with self.subTest(args=args):
                result = self.sb.run(INSTALL_HM, *args)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.sb.calls("ssh"), [])
                self.assertEqual(self.sb.calls("activate"), [])

    def test_ssh_failure_propagates_without_local_installation(self):
        result = self.sb.run(INSTALL_HM, "--host", "dev-node", MOCK_SSH_RC="255")
        self.assertEqual(result.returncode, 255)
        self.assertFalse((self.sb.home / "home.nix").exists())
        self.assertEqual(self.sb.calls("nix"), [])
        self.assertEqual(self.sb.calls("curl"), [])

    def test_target_requires_nix(self):
        result = self.sb.run(INSTALL_HM, "--host", "dev-node")
        self.assertFailed(result, "requires a working nix")
        self.assertFalse((self.sb.home / "home.nix").exists())

    @unittest.skipUnless(shutil.which("nix"), "Nix is required")
    def test_ssh_install_uses_target_identity_and_profile(self):
        self.sb.nix_on_path()
        for profile in (None, "macbook-intel"):
            with self.subTest(profile=profile), tempfile.TemporaryDirectory() as directory:
                home = Path(directory)
                args = ["--host", "remote-user@dev-node"]
                if profile:
                    args.append(profile)
                result = self.sb.run(
                    INSTALL_HM, *args, HOME=str(home), MOCK_UID="0",
                    MOCK_OS="Unsupported", MOCK_ACTIVATE_RC="7",
                )
                self.assertEqual(result.returncode, 7, result.stderr)
                build = self.sb.build_env()
                self.assertEqual(build["HM_PROFILE"], profile or "development-node")
                self.assertEqual(build["HM_USERNAME"], "remote-user")
                self.assertEqual(build["HM_HOME"], str(home))
                self.assertEqual(build["HM_CONFIG_FILE"], str(home / "home.nix"))
                self.assertEqual(
                    build["HM_FLAKE_DIR"],
                    "git+https://github.com/cmattatall/home-manager.git?rev="
                    + self.sb.env["MOCK_REVISION"],
                )
                config = (home / "home.nix").read_text()
                module = "macbook" if profile else "development-node"
                self.assertIn(f"personal.homeModules.{module}", config)
                self.assertIn('home.username = "remote-user";', config)
                self.assertEqual(self.sb.calls("activate")[-1][0], str(home))

    def test_target_safety_checks_are_preserved(self):
        self.sb.nixos()
        result = self.sb.run(INSTALL_HM, "--host", "dev-node", MOCK_LOADSTATE="loaded")
        self.assertOk(result)
        self.assertIn("home-manager-remote-user.service", result.stdout)
        config = self.sb.home / "home.nix"
        self.assertFalse(config.exists())

        config.write_text("personal edits\n")
        result = self.sb.run(INSTALL_HM, "--host", "dev-node")
        self.assertFailed(result, "already exists")
        self.assertEqual(config.read_text(), "personal edits\n")
        self.assertEqual(self.sb.calls("nix"), [])
        self.assertEqual(self.sb.calls("activate"), [])


@unittest.skipUnless(BASH and shutil.which("nix"), "Bash and Nix are required")
class RemoteHomeManagerTest(SandboxTest):
    def setUp(self):
        super().setUp()
        self.sb.nixos()
        self.sb.nix_on_path()
        # Only the downloaded script exists here, not a checkout or sibling helpers.
        self.installer = self.sb.root / "install-home-manager.sh"
        shutil.copy(INSTALL_HM, self.installer)

    def test_remote_installs_pinned_configuration_without_checkout(self):
        # Nix interpolation and quotes in HOME must survive as literal values.
        home = self.sb.home / 'quotes " and ${notNix}'
        home.mkdir()
        r = self.sb.run(self.installer, "--remote", HOME=str(home))
        self.assertOk(r)
        config = home / "home.nix"
        identity = json.loads(subprocess.check_output([
            shutil.which("nix"), "--extra-experimental-features", "nix-command flakes",
            "eval", "--impure", "--json", "--expr",
            '(import (builtins.toPath (builtins.getEnv "TEST_CONFIG"))).home',
        ], env={**os.environ, "TEST_CONFIG": str(config)}, text=True, timeout=20))
        self.assertEqual(identity, {"username": "carl", "homeDirectory": str(home)})
        self.assertIn('personal.homeModules.development-node', config.read_text())
        self.assertIn('?rev=' + self.sb.env["MOCK_REVISION"], config.read_text())
        self.assertEqual((home / ".config/home-manager/home.nix").resolve(), config.resolve())
        self.assertEqual(self.sb.build_env()["HM_CONFIG_FILE"], str(config))
        self.assertEqual(self.sb.build_env()["HM_FLAKE_DIR"],
                         "git+https://github.com/cmattatall/home-manager.git?rev=" + self.sb.env["MOCK_REVISION"])
        self.assertEqual(len(self.sb.calls("activate")), 1)
        self.assertEqual(list(self.sb.tmp.iterdir()), [])
        self.assertEqual(list(home.glob(".home.nix.*")), [])

    def test_remote_private_pins_and_imports_the_private_flake(self):
        r = self.sb.run(self.installer, "--remote", "--private", MOCK_TOKEN_REJECTED="1")
        self.assertOk(r)
        config = self.sb.home / "home.nix"
        generated = config.read_text()
        revision = self.sb.env["MOCK_REVISION"]
        self.assertIn(
            '  private = builtins.getFlake (\n'
            '    "git+ssh://git@github.com/cmattatall/home-manager-private.git?ref=main"\n'
            f'    + "&rev={revision}"\n'
            '  );\n'
            'in\n',
            generated,
        )
        self.assertIn("imports = [ personal.homeModules.development-node private.homeModules.default ];", generated)
        subprocess.check_call(
            [shutil.which("nix-instantiate"), "--parse", str(config)],
            stdout=subprocess.DEVNULL, timeout=20,
        )
        self.assertEqual(self.sb.build_env()["HM_CONFIG_FILE"], str(config))

    def test_unreachable_private_flake_creates_no_config(self):
        r = self.sb.run(self.installer, "--remote", "--private", MOCK_RESOLVE_FAIL="1")
        self.assertFailed(r, "ssh-add")
        self.assertFalse((self.sb.home / "home.nix").exists())
        self.assertEqual(self.sb.calls("activate"), [])

    def test_remote_keeps_fleet_ownership_check(self):
        for state in ("loaded", "error"):
            with self.subTest(state=state):
                r = self.sb.run(self.installer, "--remote", MOCK_LOADSTATE=state)
                self.assertEqual(r.returncode == 0, state == "loaded")
                self.assertFalse((self.sb.home / "home.nix").exists())
                self.assertEqual(self.sb.calls("nix"), [])
                self.assertEqual(self.sb.calls("activate"), [])

    def test_remote_refuses_existing_configurations(self):
        config = self.sb.home / "home.nix"
        for kind in ("file", "dangling-link", "directory"):
            with self.subTest(kind=kind):
                if kind == "file":
                    config.write_text("personal edits\n")
                elif kind == "dangling-link":
                    config.symlink_to(self.sb.home / "missing")
                else:
                    config.mkdir()
                r = self.sb.run(self.installer, "--remote")
                self.assertFailed(r, "already exists")
                self.assertEqual(self.sb.calls("nix"), [])
                if kind == "file":
                    self.assertEqual(config.read_text(), "personal edits\n")
                elif kind == "dangling-link":
                    self.assertTrue(config.is_symlink())
                if kind == "directory":
                    config.rmdir()
                else:
                    config.unlink()

    def test_resolution_and_generation_failures_do_not_create_config(self):
        for env in ({"MOCK_RESOLVE_FAIL": "1"}, {"MOCK_REVISION": "not-a-revision"}, {"MOCK_GENERATE_FAIL": "1"}):
            with self.subTest(env=env):
                r = self.sb.run(self.installer, "--remote", **env)
                self.assertNotEqual(r.returncode, 0)
                self.assertFalse((self.sb.home / "home.nix").exists())
                self.assertEqual(list(self.sb.home.glob(".home.nix.*")), [])
                self.assertEqual(self.sb.calls("activate"), [])

    def test_configuration_link_and_existing_files_are_preserved(self):
        for custom_xdg in (False, True):
            for existing in (None, "file", "dangling-link"):
                with self.subTest(xdg=custom_xdg, existing=existing), tempfile.TemporaryDirectory() as directory:
                    home = Path(directory)
                    env = {"HOME": str(home)}
                    config_root = home / ".config"
                    if custom_xdg:
                        config_root = home / "custom config"
                        env["XDG_CONFIG_HOME"] = str(config_root)
                    config = config_root / "home-manager/home.nix"
                    config.parent.mkdir(parents=True)
                    if existing == "file":
                        config.write_text("existing config\n")
                    elif existing == "dangling-link":
                        config.symlink_to(home / "missing.nix")

                    def run():
                        return self.sb.run(self.installer, "--remote", **env)

                    result = run()
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertTrue((home / "home.nix").is_file())
                    generated = (home / "home.nix").read_text()
                    self.assertIn(
                        '"git+https://github.com/cmattatall/home-manager.git"', generated,
                    )
                    self.assertRegex(generated, r'\?rev=[0-9a-f]{40}"')
                    if existing == "file":
                        self.assertEqual(config.read_text(), "existing config\n")
                    elif existing == "dangling-link":
                        self.assertEqual(config.readlink(), home / "missing.nix")
                    else:
                        self.assertEqual(config.resolve(), (home / "home.nix").resolve())

                    (home / "home.nix").write_text("personal edits\n")
                    result = run()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual((home / "home.nix").read_text(), "personal edits\n")


if __name__ == "__main__":
    unittest.main()
