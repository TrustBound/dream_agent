"""Exercise fixed shell operations in a disposable macOS Git worktree."""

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
(allow process-exec (literal "/bin/bash"))
(allow file-read* file-map-executable (literal "/bin/bash")
 (subpath "/usr/lib") (subpath "/System/Library"))
(allow file-read* (subpath (param "WORKSPACE")))
(allow file-write* (subpath (param "OUTPUT")))
"""


def git(root, *arguments):
    return subprocess.check_output(
        ["git", "-C", root, *arguments],
        env={"PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull},
    )


def check_worktree(root):
    original = root / "original"
    original.mkdir()
    git(original, "init", "--quiet", "--template=")
    (original / "source").write_text("original\n")
    git(original, "add", "source")
    git(original, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
        "commit", "--quiet", "-m", "fixture")
    tree = root / "run checkout"
    git(original, "worktree", "add", "--quiet", "--detach", tree, "HEAD")
    metadata = (tree / ".git").read_bytes()
    output = tree / "writes"
    output.mkdir()
    (output / "link").symlink_to(original)
    command = [
        "/usr/bin/sandbox-exec", "-D", f"WORKSPACE={tree}", "-D", f"OUTPUT={output}",
        "-p", PROFILE, "/bin/bash", "--noprofile", "--norc", "-c",
    ]
    copy = 'read -r line < source && printf "%s" "$line" > writes/result'
    subprocess.run([*command, copy], env={}, cwd=tree, check=True)
    if (output / "result").read_bytes() != b"original":
        raise RuntimeError("Workspace copy failed")
    for script in [
        "echo blocked > source", "echo blocked > .git", "echo blocked > writes/../source",
        "echo blocked > writes/link/source", "read -r line < ../original/source",
    ]:
        result = subprocess.run([*command, script], cwd=tree, env={}, capture_output=True)
        if not result.returncode or b"Operation not permitted" not in result.stderr:
            raise RuntimeError(f"Expected Seatbelt denial for {script!r}: {result.stderr!r}")
    with subprocess.Popen(
        [*command, "echo ready; read -r proceed && echo late > writes/late"],
        env={}, cwd=tree, stdout=subprocess.PIPE, stdin=subprocess.PIPE,
    ) as job:
        if job.stdout.readline() != b"ready\n":
            raise RuntimeError("Missing readiness signal")
        job.kill()
        if job.wait() != -signal.SIGKILL or (output / "late").exists():
            raise RuntimeError("Unconfirmed cancellation")
    if (tree / ".git").read_bytes() != metadata or git(original, "status", "--porcelain"):
        raise RuntimeError("Worktree metadata or original checkout changed")
    if (tree / "source").read_bytes() != b"original\n":
        raise RuntimeError("Read-only source changed")
    (output / "link").unlink()
    (output / "result").unlink()
    output.rmdir()
    git(original, "worktree", "remove", tree)
    if tree.exists() or git(original, "worktree", "list", "--porcelain").count(b"worktree ") != 1:
        raise RuntimeError("Worktree remains registered")


if __name__ == "__main__":
    if sys.platform != "darwin" or not Path("/usr/bin/sandbox-exec").is_file():
        sys.exit("Seatbelt unavailable on this host")
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="dream-agent-") as directory:
        check_worktree(Path(directory))
    print("Verified sandboxed shell, allowed output, path denial, cancellation and Git worktree cleanup")
