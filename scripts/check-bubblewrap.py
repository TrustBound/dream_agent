"""Probe Linux workspace isolation with a fixed, statically linked fixture."""

import fcntl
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
        with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
            with subprocess.Popen(
                command + [str(expected)], env={}, stdin=subprocess.PIPE,
                stdout=output, stderr=errors,
            ) as job:
                status = job.wait()
                output.seek(0)
                errors.seek(0)
                report = errors.read()
                if status != expected or output.read() != b"checked\n" or report:
                    raise RuntimeError(f"Workspace probe exited with {status}: {report!r}")
                # Keep the control pipe open. A surviving child still owns
                # the file even if its workspace can be unlinked.
                with (writable / "result").open() as result:
                    fcntl.flock(result, fcntl.LOCK_EX | fcntl.LOCK_NB)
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
