"""Check cancellation of a fixed process group on a Seatbelt host."""

import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


PROFILE = """
(version 1)
(deny default)
(import "dyld-support.sb")
(allow process-exec (literal (param "PROBE")))
(allow process-fork)
(allow file-read* file-map-executable (literal (param "PROBE"))
 (subpath "/usr/lib") (subpath "/System/Library"))
(allow file-read* file-write* (subpath (param "OUTPUT")))
"""


def check_group(root):
    program = root / "probe"
    source = Path(__file__).with_name("seatbelt-probe.c")
    subprocess.run(["cc", "-Wall", "-Wextra", "-Werror", source, "-o", program], check=True)
    output = root / "run workspace"
    output.mkdir()
    lock = output / "holder"
    command = [
        "/usr/bin/sandbox-exec", "-D", f"PROBE={program}", "-D", f"OUTPUT={output}",
        "-p", PROFILE, program, lock,
    ]
    with subprocess.Popen(
        command, env={}, start_new_session=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
    ) as job:
        if job.stdout.readline() != b"locked\n":
            raise RuntimeError("The sandboxed descendant did not acquire the lock")
        with lock.open() as holder:
            try:
                fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                raise RuntimeError("Expected a live lock holder")
            if os.getpgid(job.pid) != job.pid or job.pid == os.getpgrp():
                raise RuntimeError("Unexpected fixture process group")
            os.killpg(job.pid, signal.SIGKILL)
            # Both fixture processes inherit stdout. Keep stdin open so a
            # surviving descendant cannot exit just because the host did.
            if job.wait() != -signal.SIGKILL or job.stdout.read() != b"":
                raise RuntimeError("Missing fixture termination")
            fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)


def main():
    if sys.platform != "darwin" or not Path("/usr/bin/sandbox-exec").is_file():
        sys.exit("Seatbelt unavailable on this host")
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="dream-agent-") as directory:
        root = Path(directory)
        check_group(root)
    if root.exists():
        raise RuntimeError("Workspace cleanup failed")
    print("Verified Seatbelt socket denial and fixture group cleanup after cancellation")


if __name__ == "__main__":
    main()
