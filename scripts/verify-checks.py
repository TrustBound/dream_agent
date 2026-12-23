"""Verify each failure using a disposable copy of a clean package build."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib


def expect_failure(root, problem, marker):
    result = subprocess.run(["make", "check"], cwd=root, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if not result.returncode or marker not in result.stdout:
        raise SystemExit(f"Unexpected result for {problem}\n{result.stdout}")
    print(f"Detected {problem}")


def main():
    package = tomllib.loads(Path("gleam.toml").read_text())["name"]
    with tempfile.TemporaryDirectory() as directory:
        copy = Path(directory) / package
        shutil.copytree(".", copy, symlinks=True, ignore=shutil.ignore_patterns(".git"))
        suite = next(path for path in (copy / "test").rglob("*_test.gleam")
                     if "be_equal(" in path.read_text())
        original = suite.read_text()
        if package == "dream_agent":
            expected, wrong = "be_equal(5_000_000)", "be_equal(5_000_001)"
        else:
            expected, wrong = "be_equal(Allow)", 'be_equal(Deny("fixture"))'
        suite.write_text(original.replace(expected, wrong, 1))
        subprocess.run(["gleam", "format", str(suite)], check=True, cwd=copy)
        expect_failure(copy, "a failing assertion", "1 failed")
        suite.write_text(original)

        readme = copy / "README.md"
        original = readme.read_text()
        readme.write_text(original.replace("// ->", "// stale ->", 1))
        expect_failure(copy, "a stale example", "README.md:")
        readme.write_text(original)

        internal = copy / "src" / package / "internal"
        internal.mkdir(parents=True, exist_ok=True)
        (internal / "fixture.gleam").write_text("pub type Secret { Secret }\n")
        surface = copy / "src" / "invalid_surface.gleam"
        surface.write_text(f"import {package}/internal/fixture.{{type Secret, Secret}}\n"
                           "pub fn create_secret() -> Secret { Secret }\n")
        subprocess.run(["gleam", "format", "src"], check=True, cwd=copy)
        expect_failure(copy, "a leaked internal type", "Public items name hidden types:")


if __name__ == "__main__":
    main()
