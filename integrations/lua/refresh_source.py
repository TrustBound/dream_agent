"""Refresh selected Luerl blobs from a reviewed local fork commit."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile

from verify_source import verify

LOCAL = (".gitignore", "rebar.config")
ROOT_FILES = ("VERSION", "LICENSE", "rebar.config.script")
GENERATED = {"src/luerl_parse.erl", "src/luerl_scan.erl"}


def read_sources(repository, commit):
    def git(*args):
        return subprocess.check_output(
            ["git", "--no-replace-objects", "-C", repository, *args]
        )

    if not re.fullmatch("[0-9a-f]{40}", commit) or git("cat-file", "-t", commit) != b"commit\n":
        raise ValueError("Supply the full reviewed Git commit ID")
    tree = git("ls-tree", "-rz", commit, "--", "src", "include", *ROOT_FILES)
    sources = {}
    for record in tree.rstrip(b"\0").split(b"\0"):
        header, raw = record.split(b"\t", 1)
        mode, kind, oid = header.split()
        name = raw.decode()
        if (mode, kind) != (b"100644", b"blob") or name in GENERATED:
            raise ValueError(f"Unexpected source entry {name!r}")
        if (name not in ROOT_FILES and not name.startswith(("src/", "include/"))
                or any(part in ("", ".", "..", ".git") for part in name.split("/"))
                or not name.isprintable() or "\\" in name):
            raise ValueError(f"Unexpected source path {name!r}")
        sources[name] = git("cat-file", "blob", oid)
    required = {*ROOT_FILES, "src/luerl.app.src", "src/luerl.erl", "include/luerl.hrl"}
    if missing := required - sources.keys():
        raise ValueError(f"Missing Luerl files {sorted(missing)}")
    return sources


def refresh(directory, repository, commit):
    verify(directory)
    sources = read_sources(repository, commit)
    target = Path("deps/luerl")
    for name in LOCAL:
        sources[name] = (directory / target / name).read_bytes()
    notes = (directory / "VENDOR.md").read_text()
    old = re.search(r"TrustBound/luerl/tree/([0-9a-f]{40})", notes)
    if not old or notes.count(old[1]) != 2:
        raise ValueError("Check the fork references in VENDOR.md")
    notes = notes.replace(old[1], commit).replace(
        "luerl at " + old[1][:7], "luerl at " + commit[:7]
    )
    with tempfile.TemporaryDirectory(dir=directory) as work:
        stage = Path(work)
        manifest = []
        for name, data in sorted(sources.items()):
            path = stage / target / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            manifest.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
        (stage / "luerl.sha256").write_text("".join(manifest))
        (stage / "VENDOR.md").write_text(notes)
        verify(stage)
        backups = []
        try:
            for item in (target, Path("luerl.sha256"), Path("VENDOR.md")):
                original = directory / item
                backup = stage / ("old-" + item.name)
                original.rename(backup)
                backups.append((original, backup, stage / item))
                (stage / item).rename(original)
            verify(directory)
        except BaseException:
            for original, backup, new in reversed(backups):
                if original.exists():
                    original.rename(new)
                backup.rename(original)
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", type=Path)
    parser.add_argument("commit")
    args = parser.parse_args()
    refresh(Path(__file__).resolve().parent, args.repository, args.commit)
