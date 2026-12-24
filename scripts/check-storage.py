"""Apply packaged migrations to an isolated PostgreSQL server over a private socket."""

from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def server_tools():
    candidates = []
    if server := shutil.which("postgres"):
        candidates.append(Path(server).parent)
    if config := shutil.which("pg_config"):
        candidates.append(Path(subprocess.check_output([config, "--bindir"], text=True).strip()))
    candidates.append(Path("/Applications/Postgres.app/Contents/Versions/latest/bin"))
    for folder in candidates:
        if all((folder / program).is_file() for program in ("postgres", "initdb", "pg_ctl", "psql")):
            return folder
    raise SystemExit("PostgreSQL server tools required. Add the server bin directory to PATH.")


def migration_parts(file):
    up_marker = "--- migration:up"
    down_marker = "--- migration:down"
    end_marker = "--- migration:end"
    source = file.read_text()
    if any(source.count(marker) != 1 for marker in (up_marker, down_marker, end_marker)):
        raise SystemExit(f"Unexpected Dream Migrate sections in {file}")
    header, body = source.split(up_marker)
    up, body = body.split(down_marker)
    down, trailer = body.split(end_marker)
    if header.strip() or trailer.strip() or not up.strip() or not down.strip():
        raise SystemExit(f"Incomplete migration in {file}")
    return up, down


def check_copies(files, env):
    with tempfile.TemporaryDirectory(prefix="application migrations ") as directory:
        folder = Path(directory)
        command = ["gleam", "run", "-m", "dream_agent/migration", "--",
                   "copy", "--to", directory]
        before = datetime.now(timezone.utc).replace(microsecond=0)
        result = subprocess.run(command, cwd=ROOT, env=env, text=True,
                                stdout=subprocess.PIPE, check=True)
        after = datetime.now(timezone.utc)
        copies = sorted(folder.iterdir())
        if not copies or result.stdout.splitlines() != [str(file) for file in copies]:
            raise SystemExit("Expected the paths of all new SQL files in order")
        stamp = "%Y%m%d%H%M%S"
        start = datetime.strptime(copies[0].name.split("-")[0], stamp).replace(tzinfo=timezone.utc)
        if not before <= start <= after:
            raise SystemExit("The migration stamp is outside the UTC copy interval")
        for index, (source, copied) in enumerate(zip(files, copies, strict=True)):
            instant = (start + timedelta(seconds=index)).strftime(stamp)
            if copied.name != f"{instant}-dream_agent_{source.name}":
                raise SystemExit(f"Unexpected migration name {copied.name}")
            if copied.read_bytes() != source.read_bytes():
                raise SystemExit(f"Copy changed bytes in {source.name}")
        migrations = [migration_parts(file) for file in copies]

        # Simulate a later invocation without a fixed wait or a wall-clock race.
        for index, file in enumerate(copies):
            earlier = datetime(2000, 1, 1) + timedelta(seconds=index)
            file.rename(folder / (earlier.strftime(stamp) + "-" + file.name.split("-", 1)[1]))
        snapshot = {file.name: file.read_bytes() for file in folder.iterdir()}
        repeat = subprocess.run(command, cwd=ROOT, env=env, text=True,
                                stdout=subprocess.PIPE, check=True)
        if repeat.stdout or snapshot != {file.name: file.read_bytes() for file in folder.iterdir()}:
            raise SystemExit("A second copy changed the application's folder")
        future = folder / "20990101000000-host.sql"
        future.write_bytes(b"-- existing host migration")
        snapshot[future.name] = future.read_bytes()
        refused = subprocess.run(command, cwd=ROOT, env=env, text=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if (refused.returncode != 1 or refused.stdout
                or "A migration is dated in the future" not in refused.stderr
                or snapshot != {file.name: file.read_bytes() for file in folder.iterdir()}):
            raise SystemExit("The future timestamp check did not protect the application folder")
        print("Verified the CLI, UTC order, exact bytes, repeat copy and future timestamp rejection")
        return migrations


def check_writer_locks(psql, env, support):
    # Synchronize on the result of the actual start statement. The observer
    # skips locked rows and must see the new step only after COMMIT.
    start = support + (ROOT / "test/sql/writer_lock.sql").read_text()
    inspect = support + (ROOT / "test/sql/inspect_writer.sql").read_text()

    def observe(expected):
        result = subprocess.run(psql, env=env, input=inspect, text=True,
                                stdout=subprocess.PIPE, check=True)
        if result.stdout.strip() != expected:
            raise SystemExit(f"Unexpected tree, session and step visibility {result.stdout!r}")

    with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as writer:
        try:
            writer.stdin.write(start)
            writer.stdin.flush()
            if writer.stdout.readline().strip() != "4":
                raise SystemExit("The lead did not follow the child in session order")
            observe("f|f|f")
            writer.stdin.write("COMMIT;\n")
        finally:
            writer.stdin.close()
        if writer.wait():
            raise SystemExit("The journal transaction failed")
    observe("t|t|t")
    print("Verified tree and session locks and commit visibility from another connection")


def check_journal_batches(psql, env, helpers):
    inspect = helpers + (ROOT / "test/sql/inspect_batch.sql").read_text()

    def observe(expected):
        check = subprocess.run(psql, env=env, input=inspect, text=True,
                               stdout=subprocess.PIPE, check=True)
        if check.stdout.strip() != expected:
            raise SystemExit(f"Unexpected batch visibility {check.stdout!r}")

    before = "3|0|0|0|0|0"
    # A successful flush inside a transaction is provisional. Disconnect
    # before COMMIT, then check again on an independent connection.
    with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as writer:
        try:
            writer.stdin.write(helpers + """
                BEGIN;
                SET LOCAL ROLE agent_runtime;
                SET LOCAL dream_agent.scope = 'runtime';
                SELECT cardinality(started), cardinality(finished)
                  FROM agent_flush_journal(pg_temp.queued_starts(), pg_temp.queued_finishes());
            """)
            writer.stdin.flush()
            if writer.stdout.readline().strip() != "2|3":
                raise SystemExit("The writer failed before staging the mixed batch")
            observe(before)
        finally:
            writer.stdin.close()
        if writer.wait():
            raise SystemExit("Unexpected exception in the interrupted writer")
    observe(before)

    # Only the throwaway database gets this deferred failure. Check for a
    # late constraint error and ensure the standalone CALL sent no receipts.
    subprocess.run(psql, env=env, text=True, check=True, input="""
        SET ROLE fixture_migrator;
        CREATE CONSTRAINT TRIGGER fixture_refuse_commit AFTER INSERT ON agent_wakeups
          DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION agent_preserve_fact();
    """)
    failed = subprocess.run(psql, env=env, text=True, capture_output=True, input=helpers + """
        SET ROLE agent_runtime;
        CALL agent_commit_journal(pg_temp.queued_starts(), pg_temp.queued_finishes(), NULL, NULL);
    """)
    if not failed.returncode or failed.stdout or "Historical records are immutable" not in failed.stderr:
        raise SystemExit(f"Expected a failed commit without receipts: {failed.stdout!r} {failed.stderr!r}")
    observe(before)
    subprocess.run(psql, env=env, text=True, check=True, input="""
        SET ROLE fixture_migrator;
        DROP TRIGGER fixture_refuse_commit ON agent_wakeups;
    """)
    subprocess.run(psql, env=env, text=True, check=True,
                   input=helpers + (ROOT / "test/sql/commit_batch.sql").read_text())
    observe("2|3|3|6|3|3")
    print("Verified disconnection, deferred batch failure and committed visibility")


def check_wakeup_listener(psql, env, support):
    """Synchronize independent connections at SQL boundaries, without sleeps."""
    from contextlib import contextmanager

    timer = (ROOT / "test/sql/wakeup_timer.sql").read_text()
    inspect = (ROOT / "test/sql/inspect_wakeups.sql").read_text()
    # Exercise the channel and SQL emitted by the public Gleam listener.
    channel, query = subprocess.check_output(
        ["gleam", "run", "-m", "wakeup_fixture"], cwd=ROOT, env=env, text=True
    ).splitlines()
    inspect = inspect.replace(":discovery", query)
    env = dict(env, LC_ALL="C")

    @contextmanager
    def session():
        with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as client:
            try:
                yield client
            finally:
                client.stdin.close()
            if client.wait():
                raise SystemExit("PostgreSQL listener fixture failed")

    def execute(client, sql):
        client.stdin.write(sql + "\n\\echo synchronized\n")
        client.stdin.flush()
        result = []
        for line in client.stdout:
            if line.strip() == "synchronized":
                return result
            if line.strip():
                result.append(line.strip())
        raise SystemExit(f"Lost the test connection during a wake-up check {result!r}")

    def listen(client):
        # Commit LISTEN before taking a fresh snapshot. Quiet mode must be off
        # to observe the actual PostgreSQL asynchronous notification on stdout.
        execute(client, f"\\set QUIET off\nLISTEN {channel};")
        if execute(client, "SELECT pg_listening_channels();") != [channel]:
            raise SystemExit("Listener did not register on its own session")

    def verify(client, state, signaled=False):
        lines = execute(client, inspect)
        hints = [line for line in lines if "Asynchronous notification" in line]
        results = [line for line in lines if "|" in line]
        if results != [state] or len(hints) != int(signaled):
            raise SystemExit(f"Unexpected wake-up state or signal {lines!r}")
        for hint in hints:
            if not hint.startswith(f'Asynchronous notification "{channel}" received from server process with PID '):
                raise SystemExit(f"Expected a channel-only wake-up {hint!r}")

    def prepare(writer, key):
        execute(writer, f"\\set trigger {key}\n" + timer)

    with session() as writer:
        execute(writer, support)
        prepare(writer, 6200)
        execute(writer, "COMMIT;")
        with session() as listener:
            listen(listener)
            # No signal was available before startup. The rows are still ready.
            verify(listener, "1|2|2|2")
            prepare(writer, 6201)
            verify(listener, "1|2|2|2")
            execute(writer, "ROLLBACK;")
            verify(listener, "1|2|2|2")
            prepare(writer, 6201)
            execute(writer, "COMMIT;")
            # Two targets committed with one trigger share one empty hint.
            verify(listener, "2|4|4|4", True)
            execute(writer, f"NOTIFY {channel};")
            verify(listener, "2|4|4|4", True)
            for disposition, state, signal in [
                    ("claimed", "2|4|3|3", False),
                    ("ready", "2|4|4|4", True),
                    ("ready", "2|4|4|4", False)]:
                execute(writer, f"""
                    BEGIN;
                    SET LOCAL ROLE fixture_writer;
                    SET LOCAL dream_agent.organization = 'listener-fixture';
                    UPDATE agent_wakeups SET disposition = '{disposition}'
                    WHERE trigger_id = pg_temp.id(6200) AND target_id = pg_temp.id(6101);
                    COMMIT;""")
                verify(listener, state, signal)
        prepare(writer, 6202)
        execute(writer, "COMMIT;")
        with session() as recovered:
            listen(recovered)
            verify(recovered, "3|6|6|6")
    print("Verified LISTEN before discovery, transaction rollback, empty coalesced hints, release, missed signals and reconnect")


def check_protected_outputs(psql, env, support):
    # Only filtered, synthetic values may reach the disposable store.
    passed, failed = subprocess.check_output(
        ["gleam", "run", "-m", "protection_fixture"], cwd=ROOT, env=env, text=True
    ).splitlines()
    fixture = (ROOT / "test/sql/protected_outputs.sql").read_text()
    subprocess.run(psql + ["-v", f"passed={passed}", "-v", f"failed={failed}"],
                   input=support + fixture, text=True, env=env, check=True)


def read_runtime_version(psql, env):
    # Read the committed version under the unprivileged runtime role.
    value, = subprocess.check_output(psql, env=env, text=True, input="""
        BEGIN READ ONLY;
        SET LOCAL ROLE agent_runtime;
        SELECT version FROM agent_schema_version;
        COMMIT;
    """).splitlines()
    return value


def check_runtime_versions(versions, files, env):
    upgrades = [file.name.split("_")[0] for file in files]
    required = upgrades[-1]
    # The last down migration drops the table. A fresh installation recreates it.
    expected_versions = [*upgrades, *reversed(upgrades[:-1]), required]
    if versions != expected_versions:
        raise SystemExit(f"Incorrect installed versions: expected {expected_versions}, got {versions}")
    # Run every observed schema through the public startup check in one VM.
    actual = subprocess.check_output(
        ["gleam", "run", "-m", "runtime_fixture", "--", *versions],
        cwd=ROOT, env=env, text=True,
    ).splitlines()
    expected = [
        f"accepted {version}" if version == required else f"mismatch {version} {required}"
        for version in versions
    ]
    if actual != expected:
        raise SystemExit(f"Incorrect startup validation: expected {expected}, got {actual}")
    print("Verified runtime preflight across committed upgrades, rollback and reinstallation")


def check_schema(psql, env):
    def execute(sql):
        subprocess.run(psql, input=sql, text=True, env=env, check=True)

    files = sorted((ROOT / "priv/migrations").glob("*.sql"),
                   key=lambda file: int(file.name.split("_")[0]))
    def migrate(sql):
        execute("BEGIN; SET LOCAL ROLE fixture_migrator;\n" + sql + "\nCOMMIT;")

    execute("CREATE ROLE fixture_migrator NOSUPERUSER NOBYPASSRLS; "
            "GRANT USAGE, CREATE ON SCHEMA public TO fixture_migrator;")
    migrations = check_copies(files, env)
    support = (ROOT / "test/sql/support.sql").read_text()
    grant = "GRANT SELECT ON agent_schema_version TO agent_runtime;"
    versions = []
    for file, (up, _) in zip(files, migrations, strict=True):
        migrate(up)
        helpers = support
        if file.name == "10_journal_batches.sql":
            helpers += (ROOT / "test/sql/batch_support.sql").read_text()
        execute(helpers + (ROOT / "test/sql" / file.name).read_text())
        if file == files[0]:
            migrate(grant)
        versions.append(read_runtime_version(psql, env))
        if file.name == "10_journal_batches.sql":
            check_journal_batches(psql, env, helpers)
        if file.name == "4_journal_transactions.sql":
            check_writer_locks(psql, env, support)
        if file.name == "7_driver_state.sql":
            execute(support + (ROOT / "test/sql/reload_driver.sql").read_text())
    check_wakeup_listener(psql, env, support)
    execute(support + (ROOT / "test/sql/journal_scope.sql").read_text())
    check_protected_outputs(psql, env, support)
    for file, (_, down) in zip(reversed(files), reversed(migrations), strict=True):
        migrate(down)
        if file != files[0]:  # The first migration owns the version table.
            versions.append(read_runtime_version(psql, env))
    execute((ROOT / "test/sql/removed.sql").read_text())
    for up, _ in migrations:
        migrate(up)
    migrate(grant)
    versions.append(read_runtime_version(psql, env))
    check_runtime_versions(versions, files, env)
    print("PostgreSQL migrations applied, reversed and reapplied successfully")


def main():
    tools = server_tools()
    env = {name: value for name, value in os.environ.items() if not name.startswith("PG")}
    subprocess.run([tools / "postgres", "--version"], env=env, check=True)
    # The fresh server has no network listener. Its socket is inside a directory
    # private to this process's user. Never use an application connection.
    with tempfile.TemporaryDirectory(prefix="agent-pg-", dir="/tmp") as directory:
        root = Path(directory)
        data, log = root / "data", root / "server.log"
        subprocess.run([tools / "initdb", "-D", data, "-U", "fixture_owner",
                        "--auth-local=trust", "--auth-host=reject", "--encoding=UTF8",
                        "--no-locale"], env=env, check=True, stdout=subprocess.DEVNULL)
        control = [tools / "pg_ctl", "-D", data]
        try:
            subprocess.run([*control, "-l", log, "-o", f"-h '' -k {root}", "start"],
                           env=env, check=True)
            check_schema([tools / "psql", "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1",
                          "-h", root, "-U", "fixture_owner", "-d", "postgres"], env)
        except subprocess.CalledProcessError:
            if log.exists():
                print(log.read_text())
            raise
        finally:
            if (data / "postmaster.pid").exists():
                subprocess.run([*control, "stop"], env=env, check=True)


if __name__ == "__main__":
    main()
