"""Verify the optional third-party interpreter against the tracked snapshot."""

from hashlib import sha256
from pathlib import Path


def verify(directory):
    source = directory / "deps" / "luerl"
    expected = {}
    for entry in (directory / "luerl.sha256").read_text().splitlines():
        digest, name = entry.split("  ", 1)
        expected[name] = digest
    generated = {"src/luerl_parse.erl", "src/luerl_scan.erl"}
    files = {path.relative_to(source).as_posix(): path
             for path in source.rglob("*") if path.is_file() or path.is_symlink()}
    changed = set(expected) ^ (set(files) - generated)
    for name, path in files.items():
        if path.is_symlink() or (
            name in expected and sha256(path.read_bytes()).hexdigest() != expected[name]
        ):
            changed.add(name)
    if changed:
        raise SystemExit("Luerl snapshot mismatch: " + ", ".join(sorted(changed)))
    print(f"Verified {len(expected)} vendored Luerl files")


if __name__ == "__main__":
    verify(Path(__file__).resolve().parent)
