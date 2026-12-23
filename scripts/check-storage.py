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
    for file, (up, _) in zip(files, migrations):
        migrate(up)
        execute(support + (ROOT / "test/sql" / file.name).read_text())
        if file.name == "4_journal_transactions.sql":
            check_writer_locks(psql, env, support)
        if file.name == "7_driver_state.sql":
            execute(support + (ROOT / "test/sql/reload_driver.sql").read_text())
    execute(support + (ROOT / "test/sql/journal_scope.sql").read_text())
    for _, down in reversed(migrations):
        migrate(down)
    execute((ROOT / "test/sql/removed.sql").read_text())
    for up, _ in migrations:
        migrate(up)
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
