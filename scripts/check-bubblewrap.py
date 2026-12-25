"""Probe Linux workspace isolation with a fixed, statically linked fixture."""

import fcntl
import json
import os
import select
import signal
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
    for expected in (0, 17, "cancel"):
        # The failing run must prove it reached the same checks as the first.
        with tempfile.TemporaryFile() as info, tempfile.TemporaryFile() as errors:
            descriptor = info.fileno()
            arguments = [command[0], "--info-fd", str(descriptor), *command[1:], str(expected)]
            with subprocess.Popen(
                arguments, env={}, stdin=subprocess.PIPE, pass_fds=(descriptor,),
                stdout=subprocess.PIPE, stderr=errors,
            ) as job:
                if job.stdout.readline() != b"ready\n":
                    errors.seek(0)
                    raise RuntimeError(f"Workspace probe could not start: {errors.read()!r}")
                info.seek(0)
                # The launcher may return the command status while the kernel
                # is still tearing down its PID namespace. Observe both exits.
                child = os.pidfd_open(json.load(info)["child-pid"])
                try:
                    job.stdin.write(b"!")
                    job.stdin.flush()
                    if expected == "cancel":
                        if job.stdout.readline() != b"locked\n":
                            raise RuntimeError("The cancellation fixture never acquired its lock")
                        with (writable / "result").open() as result:
                            try:
                                fcntl.flock(result, fcntl.LOCK_EX | fcntl.LOCK_NB)
                            except BlockingIOError:
                                pass
                            else:
                                raise RuntimeError("The fixture has no live lock holder")
                        # Target only the namespace init pinned before the handshake.
                        signal.pidfd_send_signal(child, signal.SIGKILL)
                    status = job.wait()
                    poller = select.poll()
                    poller.register(child, select.POLLIN)
                    poller.poll()
                finally:
                    os.close(child)
                errors.seek(0)
                report = errors.read()
                if expected == "cancel":
                    valid = status != 0 and job.stdout.read() == b""
                else:
                    valid = status == expected and job.stdout.read() == b"checked\n"
                if not valid or report:
                    raise RuntimeError(f"Workspace probe exited with {status}: {report!r}")
                # Keep stdin open so a surviving child still owns the file.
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
    print("Verified bubblewrap workspace isolation and cleanup after success, failure and cancellation")


if __name__ == "__main__":
    main()
