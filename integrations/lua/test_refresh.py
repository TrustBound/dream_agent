"""Exercise the maintainer command offline with a disposable Git repository."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from refresh_source import LOCAL, ROOT_FILES, refresh
from verify_source import verify


class RefreshTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = Path(work.name)
        self.package = root / "lua"
        self.repo = root / "fork"
        self.repo.mkdir()
        self.package.mkdir()
        source = Path(__file__).resolve().parent
        for name in ("VENDOR.md", "luerl.sha256"):
            shutil.copy(source / name, self.package)
        self.target = self.package / "deps/luerl"
        shutil.copytree(source / "deps/luerl", self.target)
        for name in (*ROOT_FILES, "src/luerl.app.src", "src/luerl.erl",
                     "include/luerl.hrl", "src/new.erl", *LOCAL):
            path = self.repo / name
            path.parent.mkdir(exist_ok=True)
            path.write_bytes(b"fixture")
        self.git("init", "-q")
        self.commit()

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-C", self.repo, "-c", "user.name=Fixture",
             "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgSign=false",
             "-c", "core.hooksPath=/dev/null", *args], text=True
        ).strip()

    def commit(self):
        self.git("add", "-f", ".")
        self.git("commit", "-qm", "fixture")
        self.pin = self.git("rev-parse", "HEAD")

    def run_refresh(self):
        refresh(self.package, self.repo, self.pin)

    def snapshot(self):
        return {p.relative_to(self.package): p.read_bytes()
                for p in self.package.rglob("*") if p.is_file()}

    def test_refresh_uses_committed_sources_and_preserves_local_configuration(self):
        local = [(self.target / name).read_bytes() for name in LOCAL]
        (self.repo / "src/new.erl").write_bytes(b"dirty")
        self.run_refresh()
        verify(self.package)
        self.assertEqual((self.target / "src/new.erl").read_bytes(), b"fixture")
        self.assertFalse((self.target / "src/NOTES").exists())
        self.assertEqual(local, [(self.target / name).read_bytes() for name in LOCAL])
        self.assertEqual((self.package / "VENDOR.md").read_text().count(self.pin), 2)
        before = self.snapshot()
        self.run_refresh()
        self.assertEqual(self.snapshot(), before)

    def test_refuses_local_edits(self):
        (self.target / "VERSION").write_bytes(b"local")
        before = self.snapshot()
        with self.assertRaisesRegex(SystemExit, "VERSION"):
            self.run_refresh()
        self.assertEqual(self.snapshot(), before)

    def test_refuses_a_symbolic_ref(self):
        self.pin = "HEAD"
        with self.assertRaisesRegex(ValueError, "commit ID"):
            self.run_refresh()

    def test_refuses_missing_license(self):
        (self.repo / "LICENSE").unlink()
        self.commit()
        with self.assertRaisesRegex(ValueError, "LICENSE"):
            self.run_refresh()

    def test_refuses_symlinks(self):
        (self.repo / "src/link").symlink_to("../LICENSE")
        self.commit()
        with self.assertRaisesRegex(ValueError, "src/link"):
            self.run_refresh()

    def test_restores_the_snapshot_if_installation_fails(self):
        before = self.snapshot()
        rename = Path.rename

        def fail_manifest(path, destination):
            if destination == self.package / "luerl.sha256" and path.name == "luerl.sha256":
                raise OSError("fixture")
            return rename(path, destination)

        with patch.object(Path, "rename", fail_manifest):
            with self.assertRaisesRegex(OSError, "fixture"):
                self.run_refresh()
        self.assertEqual(self.snapshot(), before)


if __name__ == "__main__":
    unittest.main()
