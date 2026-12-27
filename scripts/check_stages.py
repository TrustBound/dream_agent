"""Reopen a test harness's stage journal in a separate workflow VM."""

from pathlib import Path
from tempfile import TemporaryDirectory
from contextlib import closing
import sqlite3
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def expect(actual, expected):
    if actual != expected:
        raise SystemExit(f"Unexpected stage observation {actual!r} instead of {expected!r}")


def run_stage(path, env, stage, receipts, stop):
    options = dict(text=True, cwd=ROOT, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with closing(sqlite3.connect(path)) as journal, subprocess.Popen(
        ["gleam", "run", "-m", "stage_fixture"], **options
    ) as vm:
        try:
            expect(vm.stdout.readline().strip(), "scenario")
            vm.stdin.write(stage + "\n")
            vm.stdin.flush()
            for position, (slot, expected) in enumerate(receipts):
                plan, key = vm.stdout.readline().strip().split(" ")
                expect(key, slot)
                if stop:
                    with journal:
                        journal.execute("INSERT INTO results VALUES (?, ?, ?, ?, ?)",
                                        (stage, plan, slot, position, expected))
                    if position == len(receipts) - 1:
                        # The last result is committed but no acknowledgement
                        # has reached the stage, so it cannot count or advance.
                        vm.stdin.write("stop fixture VM\n")
                        vm.stdin.flush()
                        expect(vm.stdout.read(), "")
                        expect(vm.wait(), 0)
                        return
                (body,) = journal.execute(
                    "SELECT body FROM results WHERE stage=? AND plan=? AND slot=? AND position=?",
                    (stage, plan, slot, position),
                ).fetchone()
                vm.stdin.write(body + "\n")
                vm.stdin.flush()
            expect(vm.stdout.read(), "recovered\n")
            expect(vm.wait(), 0)
        finally:
            if vm.poll() is None:
                vm.kill()


def check_stage_recovery(env):
    with TemporaryDirectory() as folder:
        path = Path(folder) / "receipts.sqlite"
        with closing(sqlite3.connect(path)) as journal:
            journal.execute("CREATE TABLE results(stage,plan,slot,position,body,PRIMARY KEY(stage,slot))")
        for stage, receipts in (
            ("all", [("second", "second")]),
            ("most", [("second", "second")]),
            ("map", [("first", "first"), ("last", "last")]),
            ("vote", [("0", "billing"), ("1", "returns"), ("2", "billing")]),
        ):
            run_stage(path, env, stage, receipts, True)
            run_stage(path, env, stage, receipts, False)
            print("Recovered interrupted stage with its original receipt keys:", stage)
