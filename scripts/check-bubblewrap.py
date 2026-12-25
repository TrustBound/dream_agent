"""Probe Linux workspace isolation with a fixed, statically linked fixture."""

from pathlib import Path
import subprocess
import sys
import tempfile


def check_workspace(root):
    probe = root / "fixture"
    source = Path(__file__).with_name("workspace-probe.c")
    subprocess.run(
        ["cc", "-Wall", "-Wextra", "-Werror", "-static", source, "-o", probe],
        check=True,
    )
    workspace = root / "run workspace"
    writable = workspace / "writes"
    writable.mkdir(parents=True)
    private = root / "other run"
    private.mkdir()
    (private / "input").write_text("private")
    (workspace / "input").write_text("fixture")
    (workspace / "settings").write_text("immutable")
    (writable / "other").symlink_to(private)
    (writable / "parent").symlink_to("..")
    command = [
        "/usr/bin/bwrap", "--unshare-all", "--die-with-parent", "--new-session",
        "--clearenv", "--ro-bind", probe, "/fixture",
        "--ro-bind", workspace, "/workspace",
        "--bind", writable, "/workspace/writes",
        "--chdir", "/workspace", "--", "/fixture", private / "input",
    ]
    for expected in (0, 17):
        # The failing run must prove it reached the same checks as the first.
        result = subprocess.run(command + [str(expected)], env={}, capture_output=True)
        if result.returncode != expected or result.stdout != b"checked\n" or result.stderr:
            raise RuntimeError(f"Workspace probe failed: {result!r}")
        if (writable / "result").read_text() != "fixture":
            raise RuntimeError("Missing workspace output")
        (writable / "result").unlink()
        if (workspace / "settings").read_text() != "immutable":
            raise RuntimeError("Changed sandbox settings")
        if (private / "input").read_text() != "private":
            raise RuntimeError("Changed another run")
        if set(workspace.iterdir()) != {workspace / name for name in ("input", "settings", "writes")}:
            raise RuntimeError("Unexpected workspace write")
        if set(private.iterdir()) != {private / "input"}:
            raise RuntimeError("Unexpected write in another run")


def main():
    if sys.platform != "linux" or not Path("/usr/bin/bwrap").is_file():
        sys.exit("Bubblewrap unavailable on this host")
    with tempfile.TemporaryDirectory(prefix="dream-agent-") as directory:
        root = Path(directory)
        check_workspace(root)
    if root.exists():
        raise RuntimeError("Workspace cleanup failed")
    print("Verified bubblewrap workspace isolation and cleanup after both exits")


if __name__ == "__main__":
    main()
