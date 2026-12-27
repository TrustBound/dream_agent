"""Apply packaged migrations to an isolated PostgreSQL server over a private socket."""

from check_refund import check_refund
from check_crash import check_crash_boundaries
from check_stages import check_stage_recovery
from datetime import datetime, timedelta, timezone
import os
import argparse
import platform
from time import perf_counter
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
    interrupt_write(psql, env, helpers, """
        BEGIN;
        SET LOCAL ROLE agent_runtime;
        SET LOCAL dream_agent.scope='runtime';
        SELECT cardinality(started), cardinality(finished)
          FROM agent_flush_journal(pg_temp.queued_starts(), pg_temp.queued_finishes());
    """, "2|3")
    observe(before)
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
            start = """
                BEGIN;
                SET LOCAL ROLE fixture_writer;
                SET LOCAL dream_agent.organization='listener-fixture';
                INSERT INTO agent_sessions(organization,id,created_by)
                  VALUES('listener-fixture',pg_temp.id(88100),'lee');
                INSERT INTO agent_run_trees(organization,root_run_id,generation)
                  VALUES('listener-fixture',pg_temp.id(88101),0);
                INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
                  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
                  limits,mode,driver)
                VALUES('listener-fixture',pg_temp.id(88101),pg_temp.id(88100),pg_temp.id(88102),'worker','v1',
                  pg_temp.id(88103),pg_temp.id(88101),0,'worker',ARRAY[pg_temp.id(88102)],'ready','lee',
                  ARRAY['member'],'{}','explicit','automatic');
            """
            execute(writer, start)
            verify(recovered, "3|6|6|6")
            execute(writer, "ROLLBACK;")
            verify(recovered, "3|6|6|6")
            execute(writer, start)
        # No listener at commit. The original run version is the trigger.
        execute(writer, "COMMIT;")
        with session() as reconnected:
            listen(reconnected)
            verify(reconnected, "3|7|7|6")
        execute(writer, """
            BEGIN;
            SET LOCAL ROLE fixture_writer;
            SET LOCAL dream_agent.organization='listener-fixture';
            SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_ready_wakeups() w JOIN agent_runs r
              ON r.organization=w.organization AND r.id=w.target_id AND r.root_run_id=w.root_run_id
              WHERE w.cause='run_start' AND w.trigger_id=r.run_version AND r.id=pg_temp.id(88101)
                AND w.accepted_at=r.created_at AND r.driver='automatic'), 'committed run identity');
            COMMIT;
        """)
        with session() as listener:
            listen(listener)
            # A commit after subscription and before the first scan is visible.
            prepare(writer, 6203)
            execute(writer, "COMMIT;")
            verify(listener, "4|9|9|8", True)

            def claim_state(tree, wake, count):
                execute(writer, f"""
                    BEGIN;
                    SET LOCAL ROLE fixture_writer;
                    SET LOCAL dream_agent.organization='listener-fixture';
                    UPDATE agent_run_trees SET {tree} WHERE root_run_id=pg_temp.id(88101);
                    UPDATE agent_wakeups SET {wake} WHERE trigger_id=pg_temp.id(88103);
                    COMMIT;
                """)
                verify(listener, f"4|9|{count}|8")

            live = "generation=1,owner=pg_temp.id(88104),lease_until='infinity'"
            claimed = "disposition='claimed',claimed_generation=1"
            claim_state(live, claimed, 8)
            claim_state("lease_until='-infinity'", claimed, 9)
            claim_state("owner=NULL,lease_until=NULL", claimed, 9)
            claim_state("generation=2,owner=pg_temp.id(88105),lease_until='infinity'", claimed, 9)
            claim_state("generation=2", "claimed_generation=2", 8)
            claim_state("lease_until='-infinity'", "disposition='consumed'", 8)
    print("Verified wake discovery across the subscription gap, expiry, release and takeover")
    print("Verified LISTEN before discovery, transaction rollback, empty coalesced hints, release, missed signals and reconnect")

    # Leave the listening session in a transaction. PostgreSQL defers
    # delivery until it ends. Disconnect after the answer commits.
    with session() as interrupted:
        listen(interrupted)
        execute(interrupted, "BEGIN;")
        check_competing_answers(psql, env, support)
    check_answer_takeover(psql, env, support)
    subprocess.run(psql, input=support + (ROOT / "test/sql/reload_consumption.sql").read_text(),
                   text=True, env=env, check=True)


def check_answer_takeover(psql, env, support):
    setup = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        BEGIN ISOLATION LEVEL READ COMMITTED;
        SELECT count(*) FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(9421);
    """
    takeover = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        UPDATE agent_run_trees SET owner=pg_temp.id(402),generation=3
          WHERE organization='red' AND root_run_id=pg_temp.id(9400);
        SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(9400),pg_temp.id(402),3,
          pg_temp.id(9403),pg_temp.id(9430),pg_temp.id(9421),true)).answer_ref=pg_temp.id(9416),
          'the new owner consumes the winning answer without a signal');
    """
    stale = """
        SELECT pg_temp.reject($q$SELECT agent_take_decision_answer('red',pg_temp.id(9400),pg_temp.id(401),2,
          pg_temp.id(9403),pg_temp.id(9431),pg_temp.id(9421),true)$q$,'55000');
        SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(state='finished' AND result_ref=pg_temp.id(9416))
          FROM agent_steps WHERE run_id=pg_temp.id(9400))
          AND (SELECT run_version=pg_temp.id(9430) FROM agent_runs WHERE id=pg_temp.id(9400)),
          'the stale owner cannot deliver the answer a second time');
        COMMIT;
    """
    check_stale_snapshot(psql, env, setup, takeover, stale)
    print("Verified ownership change after an interrupted decision listener")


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


def check_runtime_versions(versions, files, env, psql):
    upgrades = [file.name.split("_")[0] for file in files]
    required = upgrades[-1]
    # The last down migration drops the table. A fresh installation recreates it.
    expected_versions = [*upgrades, *reversed(upgrades[:-1]), required]
    if versions != expected_versions:
        raise SystemExit(f"Incorrect installed versions: expected {expected_versions}, got {versions}")
    # Combine the fresh installation with real observations from the
    # scoped role. Roll back the fixture grants and deliberately bad policies.
    observations = subprocess.check_output(psql, env=env, text=True, input="""
        BEGIN;
        SET LOCAL ROLE fixture_migrator;
        GRANT SELECT, INSERT ON agent_sessions TO agent_runtime;
        SET LOCAL ROLE agent_runtime;
        SELECT agent_probe_isolation('01940000-0000-7000-8000-000000016001');
        SET LOCAL ROLE fixture_migrator;
        CREATE POLICY fixture_leak ON agent_sessions FOR SELECT USING (true);
        SET LOCAL ROLE agent_runtime;
        SELECT agent_probe_isolation('01940000-0000-7000-8000-000000016001');
        SET LOCAL ROLE fixture_migrator;
        DROP POLICY fixture_leak ON agent_sessions;
        CREATE POLICY fixture_hide ON agent_sessions AS RESTRICTIVE FOR SELECT USING (false);
        SET LOCAL ROLE agent_runtime;
        SELECT agent_probe_isolation('01940000-0000-7000-8000-000000016001');
        SET LOCAL ROLE fixture_migrator;
        DROP POLICY fixture_hide ON agent_sessions;
        ALTER TABLE agent_sessions NO FORCE ROW LEVEL SECURITY;
        SET LOCAL ROLE agent_runtime;
        SELECT agent_probe_isolation('01940000-0000-7000-8000-000000016001');
        ROLLBACK;
    """).splitlines()
    if observations != ["isolated", "exposed", "hidden", "inactive"]:
        raise SystemExit(f"Incorrect startup policy observations: {observations}")
    # Run every observed schema through the public startup check in one VM.
    actual = subprocess.check_output(
        ["gleam", "run", "-m", "runtime_fixture", "--", *observations, *versions],
        cwd=ROOT, env=env, text=True,
    ).splitlines()
    expected = [
        f"accepted {version}" if version == required else f"mismatch {version} {required}"
        for version in versions
    ]
    expected.extend([
        "started", "Another tenant could read the probe",
        "Tenant could not read its own probe", "Tenant row security is not enforced",
    ])
    if actual != expected:
        raise SystemExit(f"Incorrect startup validation: expected {expected}, got {actual}")
    print("Verified scoped database observations admit only an isolated managed runtime")
    print("Verified runtime preflight across committed upgrades, rollback and reinstallation")


def check_organization_rules(psql, env, support):
    """Commit the actual checked bytes and restore them in another VM."""
    command = ["gleam", "run", "-m", "rule_fixture"]
    body = subprocess.check_output(command, cwd=ROOT, env=env, text=True).strip()
    scope = support + """
        BEGIN;
        SET LOCAL ROLE fixture_writer;
        SET LOCAL dream_agent.organization = 'red';
    """
    def query(statement, *args):
        return subprocess.check_output(
            [*psql, *args], env=env, text=True, input=scope + statement + "\nCOMMIT;\n"
        ).strip()

    def apply(change, event, *args):
        query("""
            WITH edit AS (SELECT """ + change + """::agent_rule_change AS proposed)
            SELECT agent_apply_rule(proposed,ROW(agent_lock_rules(true),
              ROW('red','lee',NULL,'{}')::agent_respondent,proposed,'allow',pg_temp.id(18012))::agent_rule_authority,
              pg_temp.id(:event)) FROM edit;
        """, "-v", f"event={event}", *args)

    identity = '00000000-0000-0000-0000-000000000000'
    catalog = 'ffffffff-ffff-ffff-ffff-ffffffffffff'
    apply("ROW('save',:'id',:'catalog',:'body')", 18010,
          "-v", f"id={identity}", "-v", f"catalog={catalog}", "-v", f"body={body}")
    saved = query("""
        SELECT body FROM agent_load_rules(agent_lock_rules(false))
          WHERE rule_id=:'id' AND catalog_id=:'catalog';
    """, "-v", f"id={identity}", "-v", f"catalog={catalog}")
    if saved != body:
        raise SystemExit("Stored organization rule changed during the round trip")
    action = subprocess.check_output([*command, "--", saved], cwd=ROOT, env=env, text=True)
    if action.strip() != "delete":
        raise SystemExit("Expected a current authorized deletion after loading the denial")
    apply("ROW('delete',:'id',NULL,NULL)", 18011, "-v", f"id={identity}")
    query("""
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_rules(agent_lock_rules(false)))
          AND (SELECT array_agg(event ORDER BY id)=ARRAY['rule.save','rule.delete']
          FROM agent_audit WHERE actor='lee' AND target=:'id'), 'managed edits and actor');
    """, "-v", f"id={identity}")
    print("Verified checked rule bytes, effective denial and authorized deletion in a new VM")


def check_model_step(psql, env, support):
    """A separate Gleam VM drives each step against committed PostgreSQL facts."""
    # The synthetic codec stores the complete scoped request and the sole
    # variable field of a scripted text receipt. No private body enters audit.
    subprocess.run(psql, env=env, check=True, text=True, input="""
        CREATE TABLE fixture_model_content (
          id uuid PRIMARY KEY, request_key text UNIQUE, body text NOT NULL
        );
        GRANT SELECT, INSERT, DELETE ON fixture_model_content TO fixture_writer;
    """)
    scope = support + """
        BEGIN;
        SET LOCAL ROLE fixture_writer;
        SET LOCAL dream_agent.organization = 'red';
    """

    def sql(statement, end="COMMIT", **values):
        params = [arg for k, v in values.items() for arg in ("-v", f"{k}={v}")]
        return subprocess.check_output(
            [*psql, *params], env=env, text=True,
            input=scope + statement + "\n" + end + ";\n"
        ).strip()

    def load(ref, number):
        return sql("""
            SELECT CASE WHEN request.id IS NULL THEN 'removed'
                        WHEN s.state='started' THEN 'started|' || request.body
                        WHEN answer.id IS NULL THEN 'removed'
                        ELSE 'finished|' || request.body || '|' || answer.body END
              FROM agent_steps s JOIN agent_billable_attempts a
                USING (organization, session_id, run_id, sequence)
              LEFT JOIN fixture_model_content request ON request.id=s.payload_ref
              LEFT JOIN fixture_model_content answer ON answer.id=s.result_ref
             WHERE s.organization='red' AND s.run_id=pg_temp.id(11)
               AND s.definition_version='v1' AND s.kind='model_call'
               AND s.call_id=:'ref' AND a.attempt_id=pg_temp.id(:number)
               AND a.provider='dream_mock' AND a.model='orders';
        """, number=number, ref=ref) or "vacant"

    def drive(ref, number, action, expected):
        with subprocess.Popen(["gleam", "run", "-m", "model_step_fixture"],
                              env=env, cwd=ROOT, text=True, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE) as vm:
            def read(command):
                tag, _, data = vm.stdout.readline().strip().partition(" ")
                if tag != command:
                    raise SystemExit(f"Expected model fixture {command!r}, got {tag!r}")
                return data

            def reply(text):
                vm.stdin.write(text + "\n")
                vm.stdin.flush()

            try:
                read("fixture")
                mode = "interrupt" if action in ("stop-rollback", "stop-commit") else "direct"
                reply(f"{ref}|01940000-0000-7000-8000-{number:012d}|{mode}")
                read("load")
                current = load(ref, number)
                if (current == "vacant") != (action != "recover"):
                    raise SystemExit(f"Unexpected vacancy during {action}")
                reply(current)
                if action != "recover":
                    request = read("admit")
                    sql("""
                        INSERT INTO fixture_model_content VALUES
                          (pg_temp.id(:number+10), :'ref', :'request');
                        SELECT sequence FROM agent_start_step(
                          'red',pg_temp.id(11),pg_temp.id(401),2,'model_call',:'ref',
                          NULL,pg_temp.id(:number+10),
                          ARRAY[ROW(pg_temp.id(:number),'dream_mock','orders')::agent_billable_dispatch]);
                    """, ref=ref, number=number, request=request)
                    reply("committed")
                    read("dispatch")
                    if load(ref, number) != "started|" + request:
                        raise SystemExit("The provider could not see its admitted request")
                    reply("visible")
                    text = read("finish")
                    end = "ROLLBACK" if action in ("rollback", "stop-rollback") else "COMMIT"
                    result = sql("""
                        INSERT INTO fixture_model_content VALUES
                          (pg_temp.id(:number+20),NULL,:'text');
                        SELECT state FROM agent_finish_step(
                          'red',pg_temp.id(11),pg_temp.id(401),2,
                          (SELECT sequence FROM agent_billable_attempts
                            WHERE organization='red' AND attempt_id=pg_temp.id(:number)),
                          pg_temp.id(:number+20),
                          ARRAY[ROW(pg_temp.id(:number+30),pg_temp.id(:number),'answer-' || :'ref',
                            10,2,0,0,1,0,NULL,NULL,NULL,NULL,NULL)::agent_charge],
                          ARRAY[ROW(pg_temp.id(:number+40),'helper',NULL,ARRAY[pg_temp.id(70)],
                            'model.returned',:'ref','ok',NULL)::agent_audit_fact],
                          '{}','{}');
                    """, end, ref=ref, number=number, text=text)
                    if result != "finished" or text != "42":
                        raise SystemExit("Missing scripted response at the result boundary")
                    if action in ("stop-rollback", "stop-commit"):
                        reply("stop")
                    else:
                        reply("committed" if action == "commit" else "lost")
                read(expected)
            finally:
                vm.stdin.close()
            if vm.stdout.read() or vm.wait():
                raise SystemExit("Unexpected model driver output or exit")

    def durable_snapshot():
        relations = (
            "agent_runs", "agent_steps", "agent_decisions", "agent_decision_records",
            "agent_tool_dispatches", "agent_tool_evidence", "agent_billable_attempts",
            "agent_usage", "agent_budgets", "agent_exposure", "agent_audit",
            "agent_feed_entries", "fixture_model_content",
        )
        rows = [f"(SELECT jsonb_agg(to_jsonb(r) ORDER BY to_jsonb(r)) FROM {name} r)"
                for name in relations]
        return sql("SELECT jsonb_build_array(" + ",".join(rows) + ");")

    drive("double", 7501, "commit", "advanced")
    before = durable_snapshot()
    local = subprocess.check_output(
        ["gleam", "run", "-m", "model_step_fixture"], cwd=ROOT, env=env, text=True,
        input="double|01940000-0000-7000-8000-000000007501|standalone\n",
    )
    if local.splitlines() != ["fixture", "rejected"] or before != durable_snapshot():
        raise SystemExit("A standalone reply reached the managed store or changed durable facts")
    print("Verified standalone reply rejection with unchanged approval, budget, receipt, run and feed rows")
    drive("double", 7501, "recover", "advanced")
    drive("interrupted", 7502, "rollback", "unconfirmed")
    drive("interrupted", 7502, "recover", "reconcile")
    drive("acknowledgement", 7503, "lost", "unconfirmed")
    drive("acknowledgement", 7503, "recover", "advanced")
    drive("stop-rollback", 7504, "stop-rollback", "stopped")
    drive("stop-rollback", 7504, "recover", "reconcile")
    drive("stop-commit", 7505, "stop-commit", "stopped")
    drive("stop-commit", 7505, "recover", "advanced")
    sql("DELETE FROM fixture_model_content WHERE id=pg_temp.id(7521);")
    drive("double", 7501, "recover", "removed")
    sql("""
        SELECT pg_temp.verify((SELECT count(*)=5 FROM agent_steps WHERE organization='red'
          AND run_id=pg_temp.id(11) AND call_id IN ('double','interrupted','acknowledgement','stop-rollback','stop-commit')), 'one start per logical step');
        SELECT pg_temp.verify((SELECT array_agg(attempt_id ORDER BY attempt_id)=ARRAY[pg_temp.id(7501),pg_temp.id(7503),pg_temp.id(7505)]
          FROM agent_usage WHERE attempt_id IN (pg_temp.id(7501),pg_temp.id(7502),pg_temp.id(7503),pg_temp.id(7504),pg_temp.id(7505))), 'one charge per committed response');
        SELECT pg_temp.verify((SELECT array_agg(target ORDER BY id)=ARRAY['double','acknowledgement','stop-commit']
          FROM agent_audit WHERE id IN (pg_temp.id(7541),pg_temp.id(7542),pg_temp.id(7543),pg_temp.id(7544),pg_temp.id(7545))
          AND event='model.returned' AND outcome='ok'), 'only committed dispositions survive');
        SELECT pg_temp.verify(NOT EXISTS (SELECT FROM fixture_model_content
          WHERE id IN (pg_temp.id(7522),pg_temp.id(7524))), 'rolled back response body');
    """)
    subprocess.run(psql, env=env, check=True, text=True, input="DROP TABLE fixture_model_content;")
    print("Verified committed admission at dispatch, typed replay in a new VM, rollback, lost acknowledgement and removal")
    print("Verified model worker interruption after rollback and commit with fresh VM reconciliation and replay")


def check_helper_admission(psql, env, support):
    # Establish the old snapshot first. Commit a competing helper in another
    # connection. A stale count must not allow the parked child to re-enter.
    setup = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8216)
          WHERE organization='red' AND id=pg_temp.id(8210);
        BEGIN ISOLATION LEVEL REPEATABLE READ;
        SELECT count(*) FROM agent_runs WHERE organization='red'
          AND root_run_id=pg_temp.id(8200) AND status='running';
    """
    competing = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        SELECT FROM agent_start_helper('red',pg_temp.id(8200),pg_temp.id(401),2,
          pg_temp.id(8202),ROW(pg_temp.id(8230),pg_temp.id(8231),pg_temp.id(8232),
            pg_temp.id(72),'research','v2','shared',pg_temp.id(8233))::agent_helper_start);
    """
    attempt = """
        SELECT pg_temp.reject($q$SELECT agent_resume_member('red',pg_temp.id(8210),
          pg_temp.id(401),2,pg_temp.id(8216),pg_temp.id(8217))$q$,'40001');
        ROLLBACK;
    """
    check_stale_snapshot(psql, env, setup, competing, attempt)
    print("Verified helper admission against a competing resume on an older snapshot")


def check_competing_park(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    setup = connection + """
        BEGIN ISOLATION LEVEL REPEATABLE READ;
        SELECT count(*) FROM agent_steps WHERE organization='red'
          AND run_id=pg_temp.id(8700) AND kind='agent_report' AND state='started';
    """
    competing = connection + """
        SELECT FROM agent_finish_step('red',pg_temp.id(8700),pg_temp.id(401),2,
          2,NULL,'{}','{}','{}','{}');
    """
    attempt = """
        SELECT pg_temp.reject($q$SELECT agent_park_for_helpers('red',pg_temp.id(8700),
          pg_temp.id(401),2,pg_temp.id(8702),pg_temp.id(8703))$q$,'40001');
        ROLLBACK;
    """
    check_stale_snapshot(psql, env, setup, competing, attempt)
    inspect = connection + """
        SELECT pg_temp.verify(EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8720))
          AND (SELECT status='running' FROM agent_runs WHERE id=pg_temp.id(8700)),
          'a concurrent report remains available to the running parent');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified a competing report prevents a stale parent from parking")


def check_competing_helper_message(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    setup = connection + """
        BEGIN ISOLATION LEVEL REPEATABLE READ;
        SELECT count(*) FROM agent_helper_messages WHERE organization='red'
          AND child_id=pg_temp.id(21010);
    """
    delivery = """SELECT FROM agent_save_helper_message(
        'red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
        ROW(pg_temp.id(21200),pg_temp.id(21201),pg_temp.id(21010),pg_temp.id(21202))::agent_scoped_message,
        ROW(pg_current_xact_id(),true,pg_temp.id(21008),'red',pg_temp.id(21000),
            pg_temp.id(21011),pg_temp.id(72),'v2',
            ROW(pg_temp.id(21200),pg_temp.id(21201),pg_temp.id(21010),pg_temp.id(21202))::agent_scoped_message
        )::agent_message_grant,pg_temp.id(21113),pg_temp.id(21114),NULL)"""
    competing = connection + delivery + ";"
    attempt = "SELECT pg_temp.reject($q$" + delivery + "$q$,'40001'); ROLLBACK;"
    check_stale_snapshot(psql, env, setup, competing, attempt)
    inspect = competing + """
        SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_steps
          WHERE run_id=pg_temp.id(21113) AND payload_ref=pg_temp.id(21202)),
          'a fresh retry after the competing delivery uses the existing step');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified one helper input after competing deliveries and reconnect")


def check_stale_snapshot(psql, env, setup, competing, attempt):
    with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as stale:
        try:
            stale.stdin.write(setup)
            stale.stdin.flush()
            if stale.stdout.readline().strip() != "1":
                raise SystemExit("Unexpected initial state for competing transactions")
            subprocess.run(psql, input=competing, text=True, env=env, check=True)
            stale.stdin.write(attempt)
        finally:
            stale.stdin.close()
        if stale.wait():
            raise SystemExit("Stale transaction did not reject the change")


def check_competing_decisions(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE FUNCTION pg_temp.propose(n integer) RETURNS agent_decisions LANGUAGE sql AS $$
          SELECT agent_open_decision('red',pg_temp.id(9100),pg_temp.id(401),2,
            pg_temp.id(9103),pg_temp.id(n+1),
            ROW(pg_temp.id(n),pg_temp.id(n+2),'plan',NULL,pg_temp.id(n+3),NULL,NULL,NULL,
              'editor',NULL,NULL,NULL,pg_temp.id(n+4))::agent_decision_proposal,
            '{}',ROW(pg_temp.id(n+5),pg_temp.id(9119),'lee',NULL)::agent_opening_event)
        $$;
    """
    setup = connection + """
        BEGIN ISOLATION LEVEL READ COMMITTED;
        SELECT count(*) FROM agent_runs WHERE organization='red'
          AND id=pg_temp.id(9100) AND run_version=pg_temp.id(9103);
    """
    winner = connection + "SELECT FROM pg_temp.propose(9150);"
    stale = """
        SELECT pg_temp.reject('SELECT pg_temp.propose(9160)','55000');
        ROLLBACK;
    """
    check_stale_snapshot(psql, env, setup, winner, stale)
    inspect = connection + """
        SELECT pg_temp.verify(EXISTS(SELECT FROM agent_decisions WHERE id=pg_temp.id(9150))
          AND NOT EXISTS(SELECT FROM agent_decisions WHERE id=pg_temp.id(9160))
          AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9165))
          AND (SELECT array_agg(position ORDER BY position)=ARRAY[1,2,3]::bigint[]
               FROM agent_feed_entries WHERE feed_id=pg_temp.id(9119)),
          'a stale competing proposal adds no decision or extra feed position');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified a stale competing decision cannot publish or park the new run version")


def check_competing_answers(psql, env, support):
    source = (ROOT / "test/sql/compete_answers.sql").read_text()
    connection = support + source

    def execute(sql):
        subprocess.run(psql, input=sql, text=True, env=env, check=True)

    execute("""
        CREATE TABLE fixture_reviewers(organization text,person text,roles text[]);
        GRANT SELECT,UPDATE ON fixture_reviewers TO fixture_writer;
        INSERT INTO fixture_reviewers VALUES('red','lee',ARRAY['reviewer']);
    """)
    setup = connection + """
        BEGIN ISOLATION LEVEL READ COMMITTED;
        SELECT count(*) FROM fixture_reviewers WHERE 'reviewer'=ANY(roles);
    """
    revoke = "UPDATE fixture_reviewers SET roles='{}' WHERE organization='red' AND person='lee';"
    refused = """
        SELECT pg_temp.verify(pg_temp.respond(9420,'approved')='refused','lost current role');
        COMMIT;
    """
    check_stale_snapshot(psql, env, setup, revoke, refused)
    execute("UPDATE fixture_reviewers SET roles=ARRAY['reviewer'] WHERE person='lee';")

    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with subprocess.Popen(psql, **options) as losing, subprocess.Popen(psql, **options) as winning:
        try:
            if read_session(winning, connection + "\nBEGIN;\nSELECT pg_temp.respond(9421,'approved');") != "closed":
                raise SystemExit("The first answer did not close the decision")
            pid = int(read_session(losing, connection + "\nSELECT pg_backend_pid();"))
            losing.stdin.write("SELECT pg_temp.respond(9422,'denied');\n")
            losing.stdin.close()
            wait_for_blocked_session(winning, losing, pid)
            winning.stdin.write("COMMIT;\n")
        finally:
            winning.stdin.close()
        if winning.wait() or losing.wait() or losing.stdout.read().strip() != "refused":
            raise SystemExit("The competing answers did not resolve to one committed winner")
    execute("DROP TABLE fixture_reviewers;")
    execute(support + (ROOT / "test/sql/reload_answers.sql").read_text())
    print("Verified competing answers, role revocation and one durable wake-up")


def check_policy_runs(psql, env, support):
    functions = support + (ROOT / "test/sql/policy_competition.sql").read_text()
    for n, winner in [(104000, "approve"), (105000, "approve"),
                      (106000, "cancel"), (107000, "cancel")]:
        scope = functions + f"""
            SET ROLE fixture_writer;
            SET dream_agent.organization='red';
            BEGIN;
            SET LOCAL fixture.run='{n}';
        """
        subprocess.run(psql, input=scope + "SELECT pg_temp.check_pending(); COMMIT;",
                       text=True, env=env, check=True)
        compete_for_work(psql, env, scope, f"SELECT pg_temp.{winner}();\n",
                         "SELECT pg_temp.verify(pg_temp.respond(31)='closed','late response refused'); COMMIT;\n")
        subprocess.run(psql, input=scope + f"SELECT pg_temp.recover('{winner}'); COMMIT;",
                       text=True, env=env, check=True)
    print("Verified role and case review under cancellation, duplicate replies and takeover")


def check_sponsor_status(psql, env, support):
    scope = support + "SET ROLE fixture_writer; SET dream_agent.organization='red';"
    compete_for_work(psql, env, scope, """
        BEGIN;
        WITH submission AS (
          SELECT ROW('red',pg_temp.id(93001),'v1','alex','suspend')::agent_sponsor_change AS change
        )
        SELECT agent_save_sponsor_change(change,
          ROW(pg_current_xact_id(),'alex',change,'allow',pg_temp.id(93003)),pg_temp.id(93005))='suspended'
          FROM submission;
    """, """
        SELECT pg_temp.verify(agent_lock_sponsor_status('red',pg_temp.id(93001))='suspended',
          'a waiting start sees the committed suspension');
    """)
    verify = support + (ROOT / "test/sql/reload_sponsor_status.sql").read_text()
    subprocess.run(psql, input=verify, text=True, env=env, check=True)
    print("Verified sponsor suspension serialized with a start, restore and actor attribution")


def check_live_reviewer(psql, env, support):
    setup = """
        SET ROLE fixture_migrator;
        CREATE TABLE fixture_reviewers(organization text,reviewer text,roles text[],
          PRIMARY KEY(organization,reviewer));
        INSERT INTO fixture_reviewers VALUES ('red','sam',ARRAY['manager']),('red','lee',ARRAY['manager']);
        GRANT SELECT,UPDATE ON fixture_reviewers TO fixture_writer;
    """
    subprocess.run(psql, input=setup, text=True, env=env, check=True)
    connection = support + (ROOT / "test/sql/authority_fixture.sql").read_text() + """
        BEGIN ISOLATION LEVEL READ COMMITTED;
        SET LOCAL ROLE fixture_writer;
        SET LOCAL dream_agent.organization='red';
    """
    withdraw = """
        UPDATE fixture_reviewers SET roles=ARRAY['reviewer']
          WHERE organization='red' AND reviewer='sam' RETURNING true;
    """
    checks = (ROOT / "test/sql/authority_checks.sql").read_text()
    compete_for_work(psql, env, connection, withdraw, checks)
    subprocess.run(psql, input="SET ROLE fixture_migrator; DROP TABLE fixture_reviewers;",
                   text=True, env=env, check=True)
    print("Verified atomic reviewer revocation and both policies after escalation")


def check_escalation_races(psql, env, support):
    # Block each stale operation behind a real uncommitted escalation.
    common = support + (ROOT / "test/sql/escalation_race.sql").read_text()
    for run, rival in [(101000, "timeout"), (102000, "reassign"), (103000, "answer")]:
        connection = common + f"""
            SET ROLE fixture_writer;
            SET dream_agent.organization='red';
            BEGIN ISOLATION LEVEL READ COMMITTED;
            SET LOCAL fixture.run='{run}';
        """
        compete_for_work(psql, env, connection,
                         "SELECT pg_temp.escalate();\n",
                         f"SELECT pg_temp.challenge('{rival}'); COMMIT;\n")
        subprocess.run(psql, input=connection + "SELECT pg_temp.history(); COMMIT;",
                       text=True, env=env, check=True)
    print("Verified escalation against a waiting deadline, transfer and answer after reconnect")


def check_timer_races(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    cancel = """
        BEGIN;
        SELECT FROM agent_lock_decision('red',pg_temp.id(9805));
        UPDATE agent_decisions SET status='closed',outcome='cancelled',closed_by='lee',closed_at=now()
          WHERE organization='red' AND id=pg_temp.id(9805) AND status='open';
        COMMIT;
    """
    respond = """
        BEGIN;
        DO $answer$
        DECLARE
          person agent_respondent := ROW('red','lee',NULL,ARRAY[]::uuid[]);
          reply agent_reviewed_answer := ROW(pg_temp.id(9905),pg_temp.id(9906),NULL,NULL,
            'answered',pg_temp.id(9965),NULL);
          basis agent_answer_authority := ROW(pg_current_xact_id(),person,ARRAY['reviewer'],pg_temp.id(9966),
            pg_temp.id(9906),reply,NULL,NULL,NULL,NULL,'allow');
        BEGIN
          PERFORM pg_temp.verify((agent_save_answer(person,reply,basis,pg_temp.id(9967),pg_temp.id(9904))).action='closed',
            'the competing answer was accepted');
        END
        $answer$;
        COMMIT;
    """
    for timer, competing, outcome in [(9820, cancel, "cancelled"), (9920, respond, "answered")]:
        setup = connection + f"""
            BEGIN ISOLATION LEVEL READ COMMITTED;
            SELECT count(*) FROM agent_pending_decision_timers('red') WHERE id=pg_temp.id({timer});
        """
        attempt = f"""
            SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id({timer}),
              '2030-01-01 01:00+00',pg_temp.id({timer+40}),NULL) IS NULL,
              'a previously selected deadline lost its eligibility');
            SELECT pg_temp.verify((SELECT d.outcome='{outcome}' AND t.fired_at IS NULL
                FROM agent_timers t JOIN agent_decisions d ON t.decision_id=d.id
                WHERE t.id=pg_temp.id({timer}))
              AND NOT EXISTS(SELECT FROM agent_pending_decision_timers('red') WHERE id=pg_temp.id({timer}))
              AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id({timer+40}))
              AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id({timer+40})),
              'the stale timer cannot publish, enqueue or replace the winner');
            COMMIT;
        """
        check_stale_snapshot(psql, env, setup, connection + competing, attempt)
    print("Verified stale timer delivery after competing cancellation and answer")


def read_session(session, query):
    session.stdin.write(query + "\n")
    session.stdin.flush()
    result = session.stdout.readline()
    if not result:
        raise SystemExit("Competing transaction lost its PostgreSQL connection")
    return result.strip()


def wait_for_blocked_session(holder, waiting, pid):
    # Observe the real lock dependency instead of guessing with a delay.
    while read_session(holder, f"SELECT pg_backend_pid()=ANY(pg_blocking_pids({pid}));") != "t":
        if waiting.poll() is not None:
            raise SystemExit("The competing operation bypassed the first transaction")


def interrupt_write(psql, env, setup, operation, expected="t"):
    """Kill only the test client after its write returns, while still uncommitted."""
    with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as client:
        try:
            result = read_session(client, setup + operation)
            if result != expected:
                raise SystemExit(f"Unexpected write before interruption: {result!r}")
            client.kill()
            if client.wait() >= 0:
                raise SystemExit("Fixture connection exited without interruption")
        finally:
            client.stdin.close()


def compete_for_work(psql, env, connection, first, second):
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with subprocess.Popen(psql, **options) as waiting, subprocess.Popen(psql, **options) as holder:
        try:
            if read_session(holder, connection + first) != "t":
                raise SystemExit("The first transaction did not acquire the expected lock")
            pid = int(read_session(waiting, connection + "SELECT pg_backend_pid();"))
            waiting.stdin.write(second)
            waiting.stdin.close()
            wait_for_blocked_session(holder, waiting, pid)
            holder.stdin.write("COMMIT;\n")
        finally:
            holder.stdin.close()
        if holder.wait() or waiting.wait():
            raise SystemExit("Competing work transactions failed")


def check_group_closure(psql, env, support):
    # Recover the committed group from migration 30. Hold the original tree
    # lock through cancellation while another dispatcher tries a new slot.
    scope = support + "SET ROLE fixture_writer; SET dream_agent.organization='red';"
    compete_for_work(psql, env, scope, """
        BEGIN;
        WITH change AS (SELECT ROW('red',pg_temp.id(19100),pg_temp.id(19104),'cancel',
          pg_temp.id(62000))::agent_control_request AS request)
        SELECT (agent_stop_required_group('red',pg_temp.id(19000),pg_temp.id(403),3,
          pg_temp.id(19002),'["research"]',ARRAY[pg_temp.id(19200)],
          ARRAY[ROW(request,ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,
            request,'allow',pg_temp.id(62001))::agent_control_authority,
            pg_temp.id(62002),pg_temp.id(62003))::agent_sibling_stop],
          pg_temp.id(62004),'{}','{}','{}')).state='finished' FROM change;
    """, """
        SELECT pg_temp.reject($q$SELECT agent_start_workflow_child('red',pg_temp.id(19000),pg_temp.id(403),3,
          pg_temp.id(19002),'["research"]','["research",2]',ROW(pg_temp.id(19300),pg_temp.id(19301),
          pg_temp.id(19302),pg_temp.id(72),'researcher','v2','shared',pg_temp.id(19303))::agent_helper_start)$q$,'55000');
        SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(62004) AND state='finished'
            FROM agent_steps WHERE run_id=pg_temp.id(19000) AND sequence=1)
          AND (SELECT outcome->>'status'='cancelled' FROM agent_runs WHERE id=pg_temp.id(19100))
          AND (SELECT count(*)=1 FROM agent_run_controls WHERE run_id=pg_temp.id(19100))
          AND (SELECT run_version=pg_temp.id(19205) FROM agent_runs WHERE id=pg_temp.id(19200))
          AND NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(19301))
          AND NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(19300)),
          'closing a failed group fences a concurrently submitted sibling');
    """)
    print("Verified concurrent child admission blocked by failure and sibling cancellation")


def check_competing_grants(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """

    def authority(label):
        return f"""SELECT (agent_require_stand_in(
          ROW('red','{label}','dana',pg_temp.id(29000)))).withdrawn_at IS NULL"""

    def withdraw(label, event):
        return f"""WITH change AS (
            SELECT ROW('withdraw',ROW('red','{label}','dana',pg_temp.id(29000))::agent_stand_in_key,
              NULL)::agent_stand_in_change AS request
          ) SELECT (agent_apply_stand_in(request,
            ROW(pg_current_xact_id(),'dana',request,'allow',pg_temp.id(29001)),
            pg_temp.id({event}))).withdrawn_at IS NOT NULL FROM change"""

    compete_for_work(psql, env, connection, authority("use-first") + ";",
                     withdraw("use-first", 29008) + "; COMMIT;")
    refused = "SELECT pg_temp.reject($q$" + authority("withdraw-first") + "$q$,'42501');"
    compete_for_work(psql, env, connection, withdraw("withdraw-first", 29009) + ";",
                     refused + " COMMIT;")
    after = connection + refused + "SELECT pg_temp.reject($q$" + authority("use-first") + "$q$,'42501'); COMMIT;"
    subprocess.run(psql, input=after, text=True, env=env, check=True)
    print("Verified both lock orders for stand-in withdrawal and a competing authority check")


def check_standing_revocation(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    candidate = "agent_standing_candidate('red',pg_temp.id(63136),pg_temp.id(63100),pg_temp.id(63121))"
    withdraw = """
        WITH who AS (SELECT ROW('red','lee',NULL,'{}')::agent_respondent AS caller),
        changed AS MATERIALIZED (
          SELECT agent_revoke_rule(caller,pg_temp.id(63136),ROW(pg_current_xact_id(),caller,
            pg_temp.id(63136),pg_temp.id(63140),'allow')::agent_rule_revocation_authority,
            pg_temp.id(63141)) FROM who
        ) SELECT count(*)=1 FROM changed;
    """
    # A reader protects the active marker. The waiting withdrawal rolls back.
    compete_for_work(psql, env, connection, f"SELECT ({candidate}).granted_by='lee';",
                     withdraw + " ROLLBACK;")
    verify = f"SELECT pg_temp.verify(({candidate}).granted_by='lee','rollback retains the grant');"
    subprocess.run(psql, input=connection + verify + " COMMIT;", text=True, env=env, check=True)

    # Reverse the lock order. A blocked reader must not reuse its old snapshot.
    revoked = f"SELECT pg_temp.verify({candidate} IS NULL,'the grant was withdrawn');"
    compete_for_work(psql, env, connection, withdraw, revoked + " COMMIT;")
    history = """
        SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_standing_rules s
          JOIN agent_rule_revocations r ON (s.organization,s.id)=(r.organization,r.rule_id)
          WHERE s.id=pg_temp.id(63136) AND r.event_key=pg_temp.id(63141)),
          'the grant and its withdrawal remain attributable after reconnect');
    """
    subprocess.run(psql, input=connection + revoked + history + " COMMIT;", text=True, env=env, check=True)
    print("Verified standing grant rollback and revocation in both lock orders")


def check_competing_exits(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    # Another automatic child survived the handoff and acquired two successive
    # processes under the same owner. Commit each registration before observing
    # its ending so the competing connection has the same process identity.
    def register(instance):
        statement = connection + f"""
            SELECT agent_register_process('red',pg_temp.id(27020),pg_temp.id(27083),3,
              pg_temp.id(27022),pg_temp.id({instance}),3);
            COMMIT;
        """
        subprocess.run(psql, input=statement, text=True, env=env, check=True)

    def observe(instance, ending):
        return f"""SELECT (agent_record_process_exit('red',pg_temp.id(27020),pg_temp.id(27083),3,
            pg_temp.id(27022),pg_temp.id({instance}),'{ending}')).ending='{ending}'"""

    register(28000)
    first = observe(28000, "transferred") + ";"
    second = "SELECT pg_temp.reject($q$" + observe(28000, "crashed") + "$q$,'55000'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    register(28001)
    first = observe(28001, "crashed") + ";"
    second = "SELECT pg_temp.verify((" + observe(28001, "crashed") + "), 'repeat confirmed exit'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    inspect = connection + """
        SELECT pg_temp.verify((SELECT array_agg((recorded).ending ORDER BY (registered).process_id)
            =ARRAY['transferred','crashed'] FROM agent_recovery_processes('red',pg_temp.id(27020),pg_temp.id(27022)))
          AND (SELECT (snapshot).crash_count=1 FROM agent_recovery_sources('red',pg_temp.id(27020)))
          AND (SELECT (snapshot).crash_count=0 FROM agent_recovery_sources('red',pg_temp.id(27000))),
          'a competing crash observation cannot replace a transfer or charge a death twice');
        COMMIT;
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified exactly one crash charge after competing process exit observations")


def check_competing_drain(psql, env, support):
    # Both competing sessions must bind role and scope in the transaction
    # being observed. A SELECT with a void result would mask the PID probe.
    setup = support + """
        SET ROLE agent_runtime;
        BEGIN;
        DO $$ BEGIN PERFORM agent_use_runtime_scope(); END $$;
    """
    first = """
        DO $$ BEGIN PERFORM agent_require_admission(pg_temp.id(27200)); END $$;
        SELECT true;
    """
    second = """
        SELECT pg_temp.verify((agent_begin_drain(pg_temp.id(27200),pg_temp.id(27201))).owner_id=pg_temp.id(27200),
          'an accepted admission completes before the drain');
        COMMIT;
    """
    compete_for_work(psql, env, setup, first, second)
    first = """
        SELECT (agent_begin_drain(pg_temp.id(27210),pg_temp.id(27211))).owner_id=pg_temp.id(27210);
    """
    second = """
        SELECT pg_temp.reject($q$SELECT agent_require_admission(pg_temp.id(27210))$q$,'55000');
        COMMIT;
    """
    interrupt_write(psql, env, setup, first)
    compete_for_work(psql, env, setup, first, second)
    inspect = setup + """
        SELECT pg_temp.reject($q$SELECT agent_require_admission(pg_temp.id(27200))$q$,'55000');
        SELECT pg_temp.reject($q$SELECT agent_require_admission(pg_temp.id(27210))$q$,'55000');
        COMMIT;
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified a concurrent admission and drain in both lock orders")


def check_competing_team_mail(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE FUNCTION pg_temp.take_report() RETURNS agent_team_deliveries LANGUAGE sql AS $$
          SELECT agent_take_team_mail(pg_temp.team_actor(25000),pg_temp.id(26010),
            pg_temp.grant_mail(25000,'take',ROW(pg_temp.id(26010),pg_temp.id(26011),pg_temp.id(25000),
              'idle',pg_temp.id(26014),pg_temp.id(25011),1),true))
        $$;
    """
    first = "BEGIN; SELECT (pg_temp.take_report()).recipient=pg_temp.id(25000);"
    second = """
        SELECT pg_temp.verify(pg_temp.take_report() IS NULL, 'the other consumer cannot duplicate the idle report');
    """
    compete_for_work(psql, env, connection, first, second)
    inspect = connection + """
        SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_steps
          WHERE run_id=pg_temp.id(25000) AND kind='notice' AND payload_ref=pg_temp.id(26014))
          AND (SELECT count(*)=1 FROM agent_team_deliveries
          WHERE action_ref=pg_temp.id(26010) AND recipient=pg_temp.id(25000)),
          'the sole journal entry belongs to the lead after reconnection');
        SELECT FROM agent_finish_step('red',pg_temp.id(25000),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified single delivery of a team idle report under real contention")


def check_competing_team_claims(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE FUNCTION pg_temp.team_actor(n integer) RETURNS agent_team_actor LANGUAGE sql AS $$
          SELECT ROW('red',pg_temp.id(25100),pg_temp.id(n),pg_temp.id(401),2,pg_temp.id(n+2))::agent_team_actor
        $$;
    """
    first = """
        BEGIN;
        SELECT (agent_claim_team_task(pg_temp.team_actor(25010),pg_temp.id(25110))).claimed_by=pg_temp.id(25010);
    """
    second = """
        SELECT pg_temp.verify(agent_claim_team_task(pg_temp.team_actor(25020),pg_temp.id(25110)) IS NULL,
          'the waiting member cannot claim the same task');
    """
    compete_for_work(psql, env, connection, first, second)
    inspect = connection + """
        SELECT pg_temp.verify((SELECT claimed_by=pg_temp.id(25010) AND status='in_progress' FROM agent_team_tasks
          WHERE id=pg_temp.id(25110)), 'only the committed winner owns the task');
        SELECT pg_temp.verify(agent_complete_team_task(pg_temp.team_actor(25020),pg_temp.id(25110)) IS NULL,
          'the losing member cannot complete the task');
        SELECT pg_temp.verify(agent_claim_team_task(pg_temp.team_actor(25020),pg_temp.id(25120)) IS NULL,
          'the claim alone cannot unblock the dependent task');
        SELECT pg_temp.verify((agent_complete_team_task(pg_temp.team_actor(25010),pg_temp.id(25110))).status='completed',
          'the original claimant can finish its work');
        SELECT pg_temp.verify((SELECT blocked_by='{}' FROM agent_load_team_tasks('red',pg_temp.id(25100),pg_temp.id(25020))
          WHERE (task).id=pg_temp.id(25120)), 'completion resolves the blocker');
        SELECT pg_temp.verify((agent_claim_team_task(pg_temp.team_actor(25020),pg_temp.id(25120))).claimed_by=pg_temp.id(25020),
          'a member can claim the unblocked dependent task');
        SELECT pg_temp.verify(agent_claim_team_task(pg_temp.team_actor(25010),pg_temp.id(25110)) IS NULL,
          'a finished task stays finished');
        UPDATE agent_run_trees SET owner=pg_temp.id(403),generation=3 WHERE root_run_id=pg_temp.id(25000);
        SELECT pg_temp.reject($q$SELECT FROM agent_complete_team_task(pg_temp.team_actor(25020),pg_temp.id(25120))$q$,'55000');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified unique team claim under real contention, rollback, dependencies and stale owner rejection")



def check_lease_renewal(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    renewal = "SELECT agent_renew_tree('red',pg_temp.id(9000),pg_temp.id(9021),3,9007199254740993)"
    lock = "SELECT generation FROM agent_run_trees WHERE root_run_id=pg_temp.id(9000) FOR UPDATE;"
    expire = "UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(9000);"

    def contend(start, attempt, finish):
        # The second statement must already be waiting on this row before
        # the first connection commits. Never infer lock order from a delay.
        options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        with subprocess.Popen(psql, **options) as waiting, subprocess.Popen(psql, **options) as holder:
            try:
                if read_session(holder, connection + "BEGIN;\n" + start) != "3":
                    raise SystemExit("Unexpected stored lease generation")
                pid = int(read_session(waiting, connection + "SELECT pg_backend_pid();"))
                waiting.stdin.write(f"SELECT pg_temp.reject($q$ {attempt} $q$,'55000');\n")
                waiting.stdin.close()
                wait_for_blocked_session(holder, waiting, pid)
                holder.stdin.write(finish + "\nCOMMIT;\n")
            finally:
                holder.stdin.close()
            if holder.wait() or waiting.wait():
                raise SystemExit("A competing lease operation did not observe committed ownership")

    contend(lock, renewal, expire)
    inspect = connection + """
        SELECT pg_temp.verify((SELECT owner=pg_temp.id(9021) AND generation=3
          AND lease_until<=clock_timestamp() FROM agent_run_trees WHERE root_run_id=pg_temp.id(9000)),
          'a renewal blocked until expiry cannot revive its lease');
    """
    subprocess.run(psql, input=inspect, text=True, env=env, check=True)
    print("Verified renewal observes database expiry after tree lock contention")


def check_message_history(execute, support):
    # The store's current permissions and content are read on a fresh connection
    # on each side of removal. Never embed body text in the immutable table.
    execute(support + """
        CREATE TABLE fixture_topic_payloads(
          organization text, reference uuid, body text NOT NULL, PRIMARY KEY(organization,reference));
        CREATE TABLE fixture_topic_readers(
          organization text, message_id uuid, person text, PRIMARY KEY(organization,message_id,person));
        GRANT SELECT ON fixture_topic_payloads,fixture_topic_readers TO fixture_writer;
        INSERT INTO fixture_topic_payloads VALUES ('red',pg_temp.id(33003),'private event');
        INSERT INTO fixture_topic_readers VALUES
          ('red',pg_temp.id(33001),'lee'),('red',pg_temp.id(33021),'lee');
    """)
    projection = support + (ROOT / "test/sql/message_read_support.sql").read_text()
    execute(projection + (ROOT / "test/sql/message_read_before.sql").read_text())
    execute(support + """
        BEGIN;
        DELETE FROM fixture_topic_payloads WHERE organization='red' AND reference=pg_temp.id(33003);
        DELETE FROM fixture_topic_readers WHERE organization='red' AND message_id=pg_temp.id(33021);
        COMMIT;
    """)
    execute(projection + (ROOT / "test/sql/message_read_after.sql").read_text())
    execute("DROP TABLE fixture_topic_readers,fixture_topic_payloads;")
    print("Verified scoped event history after body deletion, access loss and reconnect")


def check_schedule_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE FUNCTION pg_temp.tick(candidate integer) RETURNS uuid LANGUAGE sql AS $$
          SELECT agent_fire_tick('red',pg_temp.id(67000),'2024-02-01 08:00+00',pg_temp.id(67001),
            'digest','v1',pg_temp.id(candidate),NULL,pg_temp.id(candidate+1),
            ARRAY[ROW(pg_temp.id(candidate+2),pg_temp.id(67009),NULL,pg_temp.id(candidate+3))::agent_ordered_delivery])
        $$;
    """
    first = "BEGIN; SELECT pg_temp.tick(67020)=pg_temp.id(67020);"
    second = "SELECT pg_temp.verify(pg_temp.tick(67030)=pg_temp.id(67020),'same committed occurrence');"
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(id=pg_temp.id(67020))
          FROM agent_topic_messages WHERE publisher_ref=pg_temp.id(67001))
          AND (SELECT count(*)=1 FROM agent_deliveries WHERE message_id=pg_temp.id(67020))
          AND (SELECT count(*)=1 FROM agent_wakeups WHERE trigger_id=pg_temp.id(67020))
          AND (SELECT fired_at IS NOT NULL AND message_id=pg_temp.id(67020)
               FROM agent_schedule_ticks WHERE timer_id=pg_temp.id(67001)),
          'one committed occurrence with one delivery and one durable wake after reconnect');
    """)
    print("Verified schedule publication after concurrent claims and reconnect")


def check_publication_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE FUNCTION pg_temp.publish_once(candidate integer) RETURNS uuid LANGUAGE plpgsql AS $$
        BEGIN
          RETURN agent_publish_in_window('red','orders','concurrent','sliding',3600000000000,
            pg_temp.id(candidate),'v1',NULL,pg_temp.id(33003),pg_temp.id(33004),NULL,
            ARRAY[ROW(pg_temp.id(candidate+1),pg_temp.id(33007),NULL,pg_temp.id(candidate+2))::agent_ordered_delivery]);
        END
        $$;
    """
    first = "BEGIN; SELECT pg_temp.publish_once(33001)=pg_temp.id(33001);"
    second = """
        SELECT pg_temp.verify(pg_temp.publish_once(33011)=pg_temp.id(33001),
          'duplicate returns the committed identity');
    """
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)


def check_claim_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    # The renewal contention fixture left this tree expired at generation three.
    first = "BEGIN; SELECT (agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9022),9007199254740993)).generation=4;"
    second = """
        SELECT pg_temp.reject($q$SELECT agent_claim_tree('red',pg_temp.id(9000),pg_temp.id(9023),1)$q$,'55000');
    """
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)


def check_mcp_inputs(psql, env, support):
    # A fresh connection has no access to the previous process or its callbacks.
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    claim = """agent_claim_mcp_continuation('red',pg_temp.id(92000),pg_temp.id(92006),2,
        pg_temp.id(92033),pg_temp.id(92022),pg_temp.id(92023),pg_temp.id(92024),pg_temp.id(92011),
        ARRAY[ROW(pg_temp.id(92040),pg_temp.id(92050),pg_temp.id(92014))::agent_mcp_answer,
              ROW(pg_temp.id(92041),pg_temp.id(92051),pg_temp.id(92015))::agent_mcp_answer],
        pg_temp.id(92016))"""
    first = f"BEGIN; SELECT {claim};"
    second = f"SELECT pg_temp.verify(NOT {claim}, 'a concurrent worker must not resend the answers');"
    compete_for_work(psql, env, connection, first, second)
    verify = connection + f"""
        BEGIN;
        SELECT pg_temp.verify(NOT {claim}, 'lost acknowledgement cannot repeat a continuation');
        SELECT pg_temp.verify((SELECT convert_from(b.body,'UTF8')::jsonb->>'requestState'='Ab+c/=  0007'
          FROM agent_mcp_inputs i JOIN agent_content_bodies b
          ON (b.organization,b.reference)=(i.organization,i.request_ref)
          WHERE i.request_ref=pg_temp.id(92011)), 'original state survives reconnect unchanged');
        SELECT agent_save_mcp_inputs('red',pg_temp.id(92000),pg_temp.id(92006),2,pg_temp.id(92033),
          pg_temp.id(92022),pg_temp.id(92023),pg_temp.id(92024),pg_temp.id(92017),pg_temp.id(92016),'{{}}');
        COMMIT;
        BEGIN;
        SELECT pg_temp.verify(agent_claim_mcp_continuation('red',pg_temp.id(92000),pg_temp.id(92006),2,
          pg_temp.id(92033),pg_temp.id(92022),pg_temp.id(92023),pg_temp.id(92024),pg_temp.id(92017),
          '{{}}',pg_temp.id(92018)), 'state-only exchange follows the committed continuation');
        SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_mcp_continuations) AND
          (SELECT count(*)=2 FROM agent_mcp_questions),'two committed rounds share one action attempt');
        COMMIT;
    """
    subprocess.run(psql, input=verify, text=True, env=env, check=True)
    print("Verified MCP decision recovery, exact state and one dispatch under contention")


def check_input_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    accept = "(agent_accept_input('red',pg_temp.id(31000),pg_temp.id(35001),pg_temp.id(35003))).accepted_position"
    process = "(agent_record_processing('red',pg_temp.id(31000),1,'started')).processing_position"
    for receipt in (accept, process):
        first = f"BEGIN; SELECT {receipt}=1;"
        second = f"SELECT pg_temp.verify({receipt}=1,'same receipt after waiting for commit');"
        compete_for_work(psql, env, connection, first, second)
    # Another transaction accepts a different item while the first is uncommitted.
    other = accept.replace("35003", "35004")
    last = accept.replace("35003", "35005")
    compete_for_work(psql, env, connection, f"BEGIN; SELECT {other}=2;",
                     f"SELECT pg_temp.verify({last}=3,'allocate after the committed predecessor');")


def check_driver_ownership(psql, env, support):
    # Use a separate committed run per operation. First prove it would succeed
    # before takeover, then pause the public driver after observing its claim.
    operations = {
        65000: "agent_flush_journal(ARRAY[ROW('red',pg_temp.id(65000),pg_temp.id(65004),1,"
               "'user_message',NULL,NULL,pg_temp.id(65005),'{}')::agent_batch_start],'{}')",
        65100: "agent_start_dispatch('red',pg_temp.id(65100),pg_temp.id(65104),1,pg_temp.id(65102),"
               "pg_temp.id(65105),pg_temp.id(65106),pg_temp.id(65107),'old-wire')",
        65200: "agent_start_helper('red',pg_temp.id(65200),pg_temp.id(65204),1,pg_temp.id(65202),"
               "ROW(pg_temp.id(65210),pg_temp.id(65211),pg_temp.id(65212),pg_temp.id(72),'research',"
               "'v2','per_source',pg_temp.id(65213))::agent_helper_start)",
        65300: "agent_complete_run(ROW('red',pg_temp.id(65300),pg_temp.id(65304),1,1,pg_temp.id(65305),"
               "'{}','{}','{}','{}')::agent_batch_finish,pg_temp.id(65302),pg_temp.id(65306))",
        65400: "agent_release_tree('red',pg_temp.id(65400),pg_temp.id(65404),1,'{}')",
    }
    options = dict(env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    writer = support + "SET ROLE fixture_writer; SET dream_agent.organization='red';"
    runtime = support + "SET ROLE agent_runtime; SET dream_agent.scope='runtime';"
    subprocess.run(psql, env=env, text=True, check=True,
                   input=support + (ROOT / "test/sql/ownership_races.sql").read_text())
    with subprocess.Popen(["gleam", "run", "-m", "ownership_fixture"], cwd=ROOT, **options) as driver:
        try:
            if driver.stdout.readline().strip() != "snapshot":
                raise SystemExit("Missing ownership snapshot request")
            for root, operation in operations.items():
                scope = runtime if root == 65400 else writer
                subprocess.run(psql, env=env, text=True, check=True,
                               input=scope + f"BEGIN; SELECT FROM {operation}; ROLLBACK;")
                view = subprocess.check_output(psql, env=env, text=True, input=writer + f"""
                    SELECT r.organization,r.id,r.session_id,r.run_version,r.agent_ref,r.definition_version,
                      r.driver,r.status,t.owner,t.generation
                    FROM agent_runs r JOIN agent_run_trees t USING(organization,root_run_id)
                    WHERE r.id=pg_temp.id({root}) AND r.started_by='lee';
                """).strip()
                fields = view.split("|")
                exact = "|".join(fields[i] for i in (0, 1, 3, 8, 9))
                if read_session(driver, view) != exact:
                    raise SystemExit("The public driver changed the observed claim or run version")
                with subprocess.Popen(psql, **options) as old, subprocess.Popen(psql, **options) as new:
                    try:
                        pid = int(read_session(old, scope + "SELECT pg_backend_pid();"))
                        transfer = writer + f"""
                            BEGIN;
                            UPDATE agent_run_trees SET lease_until=clock_timestamp()
                              WHERE root_run_id=pg_temp.id({root});
                            SELECT (agent_claim_tree('red',pg_temp.id({root}),pg_temp.id({root+8}),
                              9007199254740993)).generation=2;
                        """
                        if read_session(new, transfer) != "t":
                            raise SystemExit("Tree takeover failed")
                        old.stdin.write(f"""
                            DO $attempt$ BEGIN PERFORM {operation};
                              RAISE EXCEPTION 'Stale operation applied';
                            EXCEPTION WHEN SQLSTATE '55000' THEN
                              PERFORM set_config('fixture.refusal',SQLSTATE,false);
                            END $attempt$;
                            SELECT current_setting('fixture.refusal');
                        """)
                        old.stdin.close()
                        wait_for_blocked_session(new, old, pid)
                        new.stdin.write("COMMIT;\n")
                    finally:
                        new.stdin.close()
                    refusal = old.stdout.readline().strip()
                    if new.wait() or old.wait() or refusal != "55000":
                        raise SystemExit("Expected an actual stale-owner refusal")
                if read_session(driver, refusal) != "snapshot":
                    raise SystemExit("The public driver did not preserve ownership loss")
                inspect = writer + f"""
                    SELECT pg_temp.verify((agent_renew_tree('red',pg_temp.id({root}),pg_temp.id({root+8}),
                      2,9007199254740993)).generation=2,'renewal preserves the replacement generation');
                    SELECT pg_temp.verify((SELECT status='running' AND run_version=pg_temp.id({root+2})
                      FROM agent_runs WHERE id=pg_temp.id({root}))
                      AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id({root})
                        AND NOT (kind='run_finished' AND state='started'))
                      AND NOT EXISTS(SELECT FROM agent_tool_dispatches WHERE run_id=pg_temp.id({root}))
                      AND NOT EXISTS(SELECT FROM agent_runs WHERE parent_run_id=pg_temp.id({root}))
                      AND NOT EXISTS(SELECT FROM agent_tree_releases WHERE root_run_id=pg_temp.id({root})),
                      'stale writes leave no effects');
                """
                subprocess.run(psql, env=env, text=True, check=True, input=inspect)
            if read_session(driver, "finished") != "complete":
                raise SystemExit("Missing final ownership receipt")
        finally:
            driver.stdin.close()
        if driver.wait():
            raise SystemExit("Public step driver failed")
    print("Verified takeover through run_next_step for journal, dispatch, child, completion and release")


def check_completion_race(psql, env, support):
    connection = support + (ROOT / "test/sql/batch_support.sql").read_text() + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        CREATE TEMP TABLE buffered AS SELECT
          pg_temp.batch_finish('red',36000,1,1,36100,36004) AS model,
          ROW('red',pg_temp.id(36000),pg_temp.id(3031),1,2,pg_temp.id(36005),
              '{}','{}','{}','{}')::agent_batch_finish AS terminal;
    """
    # The original connection buffers before takeover, then waits on
    # the uncommitted replacement and must see generation two on release.
    first = """
        BEGIN;
        UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(36000);
        SELECT (agent_claim_tree('red',pg_temp.id(36000),pg_temp.id(3031),9007199254740993)).generation=2;
    """
    second = """
        SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',ARRAY[(SELECT model FROM buffered)])$q$,'55000');
        SELECT pg_temp.reject($q$SELECT agent_complete_run((SELECT terminal FROM buffered),
          pg_temp.id(36002),pg_temp.id(36006))$q$,'55000');
    """
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with subprocess.Popen(psql, **options) as waiting, subprocess.Popen(psql, **options) as holder:
        try:
            pid = int(read_session(waiting, connection + "SELECT pg_backend_pid() FROM buffered;"))
            if read_session(holder, connection + first) != "t":
                raise SystemExit("The replacement failed to claim the buffered tree")
            waiting.stdin.write(second)
            waiting.stdin.close()
            wait_for_blocked_session(holder, waiting, pid)
            holder.stdin.write("COMMIT;\n")
        finally:
            holder.stdin.close()
        if holder.wait() or waiting.wait():
            raise SystemExit("The buffered worker failed to observe ownership transfer")


def check_dispatch_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    first = """
        BEGIN;
        UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(37000);
        SELECT (agent_claim_tree('red',pg_temp.id(37000),pg_temp.id(37003),9007199254740993)).generation=2;
    """
    second = """
        SELECT pg_temp.reject($q$SELECT agent_start_dispatch('red',pg_temp.id(37000),pg_temp.id(37003),1,
          pg_temp.id(37002),pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37007),'old-wire')$q$,'55000');
        SELECT pg_temp.reject($q$SELECT agent_start_helper('red',pg_temp.id(37000),pg_temp.id(37003),1,pg_temp.id(37002),
          ROW(pg_temp.id(37010),pg_temp.id(37011),pg_temp.id(37012),pg_temp.id(72),'research','v2',
            'per_source',pg_temp.id(37013))::agent_helper_start)$q$,'55000');
    """
    compete_for_work(psql, env, connection, first, second)


def check_session_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    first = """
        BEGIN;
        DO $$ BEGIN PERFORM agent_lock_worker('red',pg_temp.id(38000),pg_temp.id(38003),1); END $$;
        UPDATE agent_runs SET agent_ref=pg_temp.id(38005),run_version=pg_temp.id(38006)
          WHERE organization='red' AND id=pg_temp.id(38000);
        SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),1,
          pg_temp.id(38006),pg_temp.id(38004))=pg_temp.id(38005);
    """
    second = """
        BEGIN;
        SELECT pg_temp.verify((SELECT active_agent=pg_temp.id(38005) AND input_order='per_source'
          FROM agent_load_session_request(ROW('red','sam',NULL,'{}')::agent_respondent,pg_temp.id(38001),
            ROW(pg_current_xact_id(),ROW('red','sam',NULL,'{}')::agent_respondent,
              pg_temp.id(38001),pg_temp.id(38030),true)::agent_session_authority)),
          'waiting caller resolves the committed speaker');
        COMMIT;
    """
    compete_for_work(psql, env, connection, first, second)


def check_park_race(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
    """
    wake = """agent_claim_parked_work('red',pg_temp.id(39000),pg_temp.id(39081),9007199254740993,
              pg_temp.id(39090),pg_temp.id(39010),pg_temp.id(39016))"""
    first = f"BEGIN; SELECT ({wake}).claimed_generation=2;"
    second = f"SELECT pg_temp.reject($q$SELECT {wake.replace('39081','39082')}$q$,'55000');"
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)


def check_manual_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        BEGIN;
        CREATE FUNCTION pg_temp.advance_manual(version integer) RETURNS agent_runs LANGUAGE sql AS $$
          SELECT agent_claim_manual_step('red',pg_temp.id(9200),pg_temp.id(402),3,
            pg_temp.id(9232),pg_temp.id(version),agent_ref,definition_version)
          FROM agent_runs WHERE organization='red' AND id=pg_temp.id(9200)
        $$;
    """
    first = "SELECT (pg_temp.advance_manual(89211)).status='running';"
    second = "SELECT pg_temp.verify(pg_temp.advance_manual(89212) IS NULL,'stale manual command'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify(EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(9200)
          AND status='running' AND driver='manual' AND run_version=pg_temp.id(89211)),
          'one manual command advanced the resolved wait');
        SELECT pg_temp.verify(pg_temp.advance_manual(89213) IS NULL,'same owner still needs current version');
        ROLLBACK;
    """)
    print("Verified competing manual advances after answer and takeover")


def check_start_race(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
        BEGIN;
        CREATE FUNCTION pg_temp.start_reserved(version integer) RETURNS agent_runs LANGUAGE sql AS $$
          SELECT agent_start_reserved_run(
            ROW(claimed_in,organization,worker,target_id,trigger_id,target_id,trigger_id,0,capacity_ref,true),
            ROW(pg_current_xact_id(),organization,worker,target_id,trigger_id,target_id,trigger_id,1,capacity_ref,true),
            pg_temp.id(version))
          FROM agent_capacity_reservations WHERE capacity_ref=pg_temp.id(89112)
        $$;
    """
    first = "SELECT (pg_temp.start_reserved(89115)).status='running';"
    second = "SELECT pg_temp.reject('SELECT pg_temp.start_reserved(89116)','55000'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify(EXISTS(SELECT FROM agent_wakeups w JOIN agent_runs r
          ON (r.organization,r.id)=(w.organization,w.target_id)
          WHERE w.trigger_id=pg_temp.id(89102) AND w.disposition='consumed' AND w.claimed_generation=1
            AND r.status='running' AND r.run_version=pg_temp.id(89115)),'one committed transition');
        ROLLBACK;
    """)
    print("Verified competing automatic starts after claim and transition rollback")


def check_slot_race(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
        CREATE FUNCTION pg_temp.book(server integer, reservation integer) RETURNS boolean LANGUAGE sql AS $$
          SELECT agent_reserve_slot('red',pg_temp.id(server),pg_temp.id(89020),pg_temp.id(reservation),
            pg_temp.id(40011),pg_temp.id(40000))
        $$;
        BEGIN;
    """
    first = "SELECT pg_temp.book(89021,89022);"
    second = "SELECT pg_temp.verify(NOT pg_temp.book(89023,89024),'one reservation wins'); COMMIT;"
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify((SELECT disposition='ready' FROM agent_wakeups
          WHERE trigger_id=pg_temp.id(40011) AND target_id=pg_temp.id(40000)),
          'lack of capacity preserves the wake');
        SELECT pg_temp.verify(agent_release_slot('red',pg_temp.id(89021),pg_temp.id(89022)),
          'return unused capacity');
        SELECT pg_temp.verify(pg_temp.book(89023,89024),'another owner reserves returned capacity');
        SELECT pg_temp.verify(NOT agent_release_slot('red',pg_temp.id(89021),pg_temp.id(89022))
          AND NOT pg_temp.book(89021,89025),'delayed release cannot free the replacement');
        COMMIT;
    """)
    print("Verified exclusive managed reservation and delayed release across workers")


def check_work_race(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
        CREATE FUNCTION pg_temp.claim_work(server integer, reservation integer) RETURNS agent_wakeups LANGUAGE sql AS $$
          SELECT agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id(server),
            pg_temp.id(40000),pg_temp.id(40010),pg_temp.id(40000),pg_temp.id(40002),0,
            pg_temp.id(reservation),true)::agent_work_admission,9007199254740993)
        $$;
    """
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    command = ["gleam", "run", "-m", "claim_fixture"]

    def expect(vm, expected, reply=None):
        actual = vm.stdout.readline().strip() if reply is None else read_session(vm, reply)
        if actual != expected:
            raise SystemExit(f"Expected {expected!r} from claim driver, got {actual!r}")

    with subprocess.Popen(command, cwd=ROOT, **options) as full:
        expect(full, "target")
        expect(full, "reserve 40010", "40010")
        expect(full, "full", "full")
        if full.wait():
            raise SystemExit("Capacity exhaustion failed")

    # Each gleam run rewrites the shared .app descriptor. The first VM must
    # finish loading it before the next build starts. Both claimants still
    # compete on the same uncommitted transaction below.
    from contextlib import ExitStack
    with ExitStack() as drivers:
        holder = drivers.enter_context(subprocess.Popen(psql, **options))
        other = drivers.enter_context(subprocess.Popen(psql, **options))
        winner = drivers.enter_context(subprocess.Popen(command, cwd=ROOT, **options))
        expect(winner, "target")
        contender = drivers.enter_context(subprocess.Popen(command, cwd=ROOT, **options))
        try:
            expect(winner, "reserve 40010", "40010")
            expect(winner, "claim 40010 40040", "40040")
            transaction = read_session(holder, connection + "BEGIN; SELECT pg_current_xact_id();")
            first = "SELECT (pg_temp.claim_work(40030,40040)).claimed_generation=1;"
            if read_session(holder, first) != "t":
                raise SystemExit("The first worker did not acquire the trigger")
            expect(contender, "target")
            expect(contender, "reserve 40010", "40010")
            expect(contender, "claim 40010 40041", "40041")
            if read_session(other, connection + "SELECT pg_temp.claim_work(40031,40041) IS NULL;") != "t":
                raise SystemExit("A locked tree was claimed twice")
            expect(contender, "release 40041", "miss")
            expect(contender, "miss", "released")
            if read_session(holder, "COMMIT; SELECT 1;") != "1":
                raise SystemExit("Work claim did not commit")
            expect(winner, "held 40040 1", "1")
        finally:
            for process in (holder, other, winner, contender):
                process.stdin.close()
        if holder.wait() or other.wait() or winner.wait() or contender.wait():
            raise SystemExit("Competing queue admissions failed")
    print("Verified claim driver capacity exhaustion, committed transfer and competing release")
    return transaction


def measure_budget(psql, env, support, runs):
    # Repeat the existing organization reservation race across the loaded trees.
    # Use separate synthetic attempts, with no provider calls or usage receipts.
    scope = support + "SET ROLE fixture_writer; SET dream_agent.organization='load';"
    subprocess.run(psql, env=env, input=scope + """
        INSERT INTO agent_budgets(organization,id,scope,amount,unit,spend_mode)
          VALUES ('load',pg_temp.id(41101),'organization',1250,'microdollars','reservation');
        INSERT INTO agent_billable_attempts
          (organization,attempt_id,run_id,session_id,sequence,provider,model,started_at)
          SELECT organization,pg_temp.id((row_number() OVER (ORDER BY run_id))::integer),run_id,session_id,sequence,'load','small',now()
          FROM agent_steps;
    """, text=True, check=True)
    connection = scope + """
        BEGIN;
        CREATE FUNCTION pg_temp.reserve_load(member uuid) RETURNS boolean LANGUAGE plpgsql AS $$
        BEGIN
          PERFORM agent_admit_budgets('load',member,(SELECT owner FROM agent_run_trees t JOIN agent_billable_attempts b
            ON t.root_run_id=b.run_id WHERE b.attempt_id=member),1,'catalog',ARRAY[
            ROW(pg_temp.id(41101),'organization',1250,'microdollars','reservation',1250,NULL)::agent_budget_charge]);
          RETURN true;
        EXCEPTION WHEN check_violation THEN
          IF SQLERRM <> 'Budget unavailable' THEN RAISE; END IF;
          RETURN false;
        END
        $$;
    """
    start = perf_counter()
    compete_for_work(psql, env, connection,
        "SELECT pg_temp.reserve_load((SELECT min(attempt_id::text)::uuid FROM agent_billable_attempts WHERE provider='load'));",
        f"SELECT pg_temp.verify(count(*)={runs} AND count(*) FILTER "
        "(WHERE pg_temp.reserve_load(attempt_id))=0,'shared cap') FROM agent_billable_attempts WHERE provider='load'; COMMIT;\n")
    elapsed = perf_counter() - start
    subprocess.run(psql, env=env, text=True, check=True, input=scope + """
        SELECT pg_temp.verify(count(*)=1 AND sum(outstanding_amount)=1250,'one reservation')
        FROM agent_exposure;
    """)
    print(f"Shared reservation race with barrier {elapsed:.6f}s, one winner and {runs} refusals")


def measure_journal(psql, env, support, runs):
    _, discovery = subprocess.check_output(
        ["gleam", "run", "-m", "wakeup_fixture"], cwd=ROOT, env=env, text=True
    ).splitlines()
    setup = support + (ROOT / "test/sql/batch_support.sql").read_text()
    setup += (ROOT / "test/sql/load_journal.sql").read_text().replace(":runs", str(runs))
    with subprocess.Popen(psql, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as writer:
        try:
            if read_session(writer, setup + "SELECT true;") != "t":
                raise SystemExit("Load setup failed")
            start = perf_counter()
            for phase in ("false", "true"):
                if read_session(writer, f"CALL pg_temp.commit_work({phase}); SELECT true;") != "t":
                    raise SystemExit("Journal acknowledgement failed")
            committed = perf_counter()
        finally:
            writer.stdin.close()
        if writer.wait():
            raise SystemExit("Journal writer failed")
    # Fresh connection, no listener. Include reconnect and discovery in latency.
    query = f"""SET ROLE fixture_writer; SET dream_agent.organization='load';
        WITH ready AS ({discovery})
        SELECT count(*), count(DISTINCT target_id), count(DISTINCT trigger_id)
        FROM ready WHERE organization='load' AND disposition='ready';"""
    observed = subprocess.check_output(psql, text=True, env=env, input=query).strip()
    recovered = perf_counter()
    if observed != f"{runs}|{runs}|{runs}":
        raise SystemExit(f"Missing or duplicated journal wakes: {observed}")
    # Contend on every durable trigger in the same order. Observe the lock,
    # then prove that the contender cannot claim any already committed work.
    scope = """BEGIN; SET LOCAL ROLE agent_runtime; SET LOCAL dream_agent.scope='runtime';"""
    claims = """
        WITH pending AS MATERIALIZED (
          SELECT w.*,t.owner,t.generation FROM agent_wakeups w JOIN agent_run_trees t
            USING (organization,root_run_id) WHERE w.organization='load' ORDER BY w.trigger_id
        ), attempts AS MATERIALIZED (
          SELECT (agent_claim_wakeup(organization,root_run_id,owner,generation,trigger_id,target_id)).trigger_id AS won
          FROM pending
        )
    """
    compete_for_work(psql, env, support + scope,
                     claims + f"SELECT count(won)={runs} FROM attempts;",
                     claims + f"SELECT pg_temp.verify(count(*)={runs} AND count(won)=0,"
                     "'no duplicate claims') FROM attempts; COMMIT;\n")
    contested = perf_counter()
    if subprocess.check_output(psql, text=True, env=env, input=query).strip() != "0|0|0":
        raise SystemExit("Claimed wakes remained discoverable under live ownership")
    print(f"Workload {platform.system()} {platform.machine()} {os.cpu_count()} logical CPUs, "
          f"{runs} runs, start and finish batches in {committed-start:.6f}s, "
          f"{2*runs/(committed-start):.2f} journal boundaries/s, "
          f"acknowledgement to rediscovery {(recovered-committed)*1000:.3f}ms, "
          f"contested claims including connections and barrier {contested-recovered:.6f}s", flush=True)


def check_missed_wake_race(psql, env, support):
    _, discovery = subprocess.check_output(
        ["gleam", "run", "-m", "wakeup_fixture"], cwd=ROOT, env=env, text=True
    ).splitlines()

    def execute(sql):
        subprocess.run(psql, env=env, text=True, check=True, input=support + sql.replace(":discovery", discovery))

    # No listener at acceptance. A busy slot cannot consume the trigger.
    execute((ROOT / "test/sql/accept_wake_race.sql").read_text())
    execute("""
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
        CREATE FUNCTION pg_temp.reserve(worker integer, slot integer, reservation integer)
        RETURNS boolean LANGUAGE sql AS $$
          SELECT agent_reserve_slot('red',pg_temp.id(worker),pg_temp.id(slot),pg_temp.id(reservation),
            pg_temp.id(89502),pg_temp.id(89500))
        $$;
        SELECT pg_temp.verify(pg_temp.reserve(89520,89511,89521),'slot occupied');
        SELECT pg_temp.verify(NOT pg_temp.reserve(89510,89511,89512),'no capacity');
        SELECT pg_temp.verify(EXISTS(SELECT FROM (:discovery) w WHERE trigger_id=pg_temp.id(89502)),
          'accepted trigger survived the missed signal and busy slot');
        SELECT pg_temp.verify(agent_release_slot('red',pg_temp.id(89520),pg_temp.id(89521)),'return slot');
        SELECT pg_temp.verify(pg_temp.reserve(89510,89511,89512) AND pg_temp.reserve(89513,89514,89515),
          'independent reservations');
    """)
    connection = support + """
        SET ROLE agent_runtime;
        SET dream_agent.scope='runtime';
        CREATE FUNCTION pg_temp.claim_start(server integer, reservation integer)
        RETURNS agent_wakeups LANGUAGE sql AS $$
          SELECT agent_claim_reserved_work(ROW(pg_current_xact_id(),'red',pg_temp.id(server),
            pg_temp.id(89500),pg_temp.id(89502),pg_temp.id(89500),pg_temp.id(89502),0,
            pg_temp.id(reservation),true)::agent_work_admission,9007199254740993)
        $$;
    """
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with subprocess.Popen(psql, **options) as first, subprocess.Popen(psql, **options) as other:
        try:
            if read_session(first, connection + "BEGIN; SELECT (pg_temp.claim_start(89510,89512)).claimed_generation=1;") != "t":
                raise SystemExit("Missing start claim")
            if read_session(other, connection + "SELECT pg_temp.claim_start(89513,89515) IS NULL;") != "t":
                raise SystemExit("Competing claim advanced")
            if read_session(first, "COMMIT; SELECT 1;") != "1":
                raise SystemExit("Claim did not commit")
        finally:
            first.stdin.close()
            other.stdin.close()
        if first.wait() or other.wait():
            raise SystemExit("Start claimant failed")
    execute("""
        BEGIN;
        SET LOCAL ROLE agent_runtime;
        SET LOCAL dream_agent.scope='runtime';
        SELECT pg_temp.verify(agent_release_slot('red',pg_temp.id(89513),pg_temp.id(89515)),'return losing slot');
        SELECT pg_temp.verify((agent_start_reserved_run(
          ROW(claimed_in,organization,worker,target_id,trigger_id,target_id,trigger_id,0,capacity_ref,true),
          ROW(pg_current_xact_id(),organization,worker,target_id,trigger_id,target_id,trigger_id,1,capacity_ref,true),
          pg_temp.id(89516))).status='running','consume exactly the winning wake')
          FROM agent_capacity_reservations WHERE capacity_ref=pg_temp.id(89512);
        COMMIT;
    """)
    execute((ROOT / "test/sql/inspect_wake_race.sql").read_text())
    print("Verified one accepted wake, one winning disposition and no dormant dispatch")


def check_provider_ledger(psql, env, support, execute):
    execute(support + (ROOT / "test/sql/billing_race.sql").read_text())
    scoped = support + (ROOT / "test/sql/billing_support.sql").read_text()
    interrupt_write(psql, env, scoped + "BEGIN;", "SELECT pg_temp.dispatch(98101,98301,98001,1250,401,1);")
    execute(scoped + """
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_billable_attempts WHERE attempt_id=pg_temp.id(98301))
          AND NOT EXISTS(SELECT FROM agent_exposure WHERE attempt_id=pg_temp.id(98301)),
          'interrupted admission leaves no attempt or reservation');
    """)
    # Check an unbounded request while the entire reservation is still free.
    execute(scoped + "SELECT pg_temp.reject('SELECT pg_temp.dispatch(98102,98305,98001,NULL,401,1)','23514');")
    compete_for_work(
        psql, env, scoped + "BEGIN;",
        "SELECT pg_temp.dispatch(98101,98301,98001,1250,401,1);",
        "SELECT pg_temp.reject('SELECT pg_temp.dispatch(98102,98302,98001,1250,401,1)','23514'); COMMIT;",
    )
    compete_for_work(
        psql, env, scoped + "BEGIN;",
        "SELECT pg_temp.dispatch(98100,98303,98002,NULL,401,1);",
        "SELECT pg_temp.dispatch(98200,98304,98002,NULL,403,1); COMMIT;",
    )
    execute(scoped + (ROOT / "test/sql/billing_receipts.sql").read_text())


def check_budget_race(psql, env, support):
    takeover = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
        UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(8200);
        SELECT FROM agent_claim_tree('red',pg_temp.id(8200),pg_temp.id(41050),9007199254740993);
    """
    subprocess.run(psql, input=takeover, text=True, env=env, check=True)
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
        CREATE FUNCTION pg_temp.reserve(n integer) RETURNS boolean LANGUAGE plpgsql AS $$
        BEGIN
          PERFORM agent_admit_budgets('red',pg_temp.id(n),pg_temp.id(CASE WHEN n=41002 THEN 41050 ELSE 401 END),
            3,'catalog',CASE WHEN n=41002 THEN ARRAY[
            ROW(pg_temp.id(41101),'organization',1250,'microdollars','reservation',1250,NULL)::agent_budget_charge
          ] ELSE ARRAY[
            ROW(pg_temp.id(41101),'organization',1250,'microdollars','reservation',1250,NULL)::agent_budget_charge,
            ROW(pg_temp.id(41100),'tree',1250,'microdollars','reservation',1250,NULL)::agent_budget_charge
          ] END);
          RETURN true;
        END
        $$;
    """
    compete_for_work(psql, env, connection, "SELECT pg_temp.reserve(41001);",
                     "SELECT pg_temp.reject('SELECT pg_temp.reserve(41002)','23514'); COMMIT;\n")


def check_remote_wait(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    # Simulate an owner on a different connection, with no notifications
    # delivered to the observer before or between committed transitions.
    changes = """
        BEGIN;
        UPDATE agent_runs SET status='waiting', run_version=pg_temp.id(42005) WHERE id=pg_temp.id(42000);
        UPDATE agent_runs SET status='running', run_version=pg_temp.id(42006) WHERE id=pg_temp.id(42000);
        COMMIT;
        UPDATE agent_runs SET status='waiting', run_version=pg_temp.id(42007) WHERE id=pg_temp.id(42000);
        UPDATE agent_runs SET status='running', run_version=pg_temp.id(42008) WHERE id=pg_temp.id(42000);
    """
    subprocess.run(psql, input=connection + changes, env=env, text=True, check=True)
    observe = """
        SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),
          'on_pause_or_finish')=pg_temp.id(42007) AND
          agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),'on_finish') IS NULL,
          'remote callers disagree only by their explicit wait choice');
    """
    subprocess.run(psql, input=connection + observe, env=env, text=True, check=True)
    finish = """
        SELECT FROM agent_claim_tree('red',pg_temp.id(42000),pg_temp.id(42080),9007199254740993);
        CREATE FUNCTION pg_temp.control(v integer,op text) RETURNS agent_runs LANGUAGE sql AS $$
          WITH change AS (SELECT ROW('red',pg_temp.id(42000),pg_temp.id(v),op,
            pg_temp.id(v+30))::agent_control_request AS request)
          SELECT agent_control_run(request,ROW(pg_current_xact_id(),
            ROW('red','lee',NULL,'{}')::agent_respondent,request,'allow',pg_temp.id(42091)),
            pg_temp.id(42080),1,pg_temp.id(v+1),pg_temp.id(v+40)) FROM change
        $$;
        SELECT FROM pg_temp.control(42008,'cancel');
        SELECT FROM pg_temp.control(42009,'resume');
    """
    subprocess.run(psql, input=connection + finish, env=env, text=True, check=True)


def check_subject_resolution(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        CREATE FUNCTION pg_temp.resolve(n integer) RETURNS uuid LANGUAGE sql AS $$
          SELECT agent_resolve_delivery_session('red',pg_temp.id(n+2),pg_temp.id(n+3),
            'lee','shared',pg_current_xact_id(),pg_temp.id(82006),true)
        $$;
        BEGIN;
        DO $$ BEGIN PERFORM agent_use_runtime_scope(); END $$;
    """
    first = "SELECT pg_temp.resolve(82010)=pg_temp.id(82013);"
    second = "SELECT pg_temp.verify(pg_temp.resolve(82020)=pg_temp.id(82013),'one mapping'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(82023))
          AND (SELECT array_agg(source_item ORDER BY accepted_position)=ARRAY[pg_temp.id(82012),pg_temp.id(82022)]
            FROM agent_session_inputs WHERE session_id=pg_temp.id(82013)), 'one session and two inputs');
        COMMIT;
    """)
    print("Verified concurrent subject resolution without duplicate sessions")


def check_message_caps(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        CREATE FUNCTION pg_temp.attempt(candidate integer) RETURNS uuid LANGUAGE sql AS $$
          SELECT agent_publish_in_window('red','limited',candidate::text,'fixed',3600000000000,
            pg_temp.id(candidate),'v1',NULL,pg_temp.id(81004),pg_temp.id(81002),pg_temp.id(81000),
            ARRAY[ROW(pg_temp.id(candidate+1),pg_temp.id(81101),NULL,pg_temp.id(81005))::agent_ordered_delivery])
        $$;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    first = "SELECT pg_temp.attempt(81200)=pg_temp.id(81200);"
    second = "SELECT pg_temp.verify(pg_temp.attempt(81210) IS NULL,'competing publication refused'); COMMIT;"
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify((SELECT publications=1 AND deliveries=1 FROM agent_message_usage
          WHERE root_run_id=pg_temp.id(81000)) AND (SELECT count(*)=1 FROM agent_message_refusals
          WHERE message_id=pg_temp.id(81210)) AND NOT EXISTS(SELECT FROM agent_wakeups
          WHERE trigger_id=pg_temp.id(81210)), 'one winner across distinct keys after reconnect');
        SET LOCAL dream_agent.organization='blue';
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_message_usage WHERE root_run_id=pg_temp.id(81000))
          AND NOT EXISTS(SELECT FROM agent_message_refusals WHERE message_id=pg_temp.id(81210)),
          'no cross-tenant counters or refusal records');
        COMMIT;
    """)
    print("Verified atomic message caps across competing publishers, rollback and reconnect")


def check_combined_feed(psql, env, support, restart):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        INSERT INTO agent_sessions(organization,id,created_by)
          SELECT 'red',pg_temp.id(n),'lee' FROM unnest(ARRAY[87000,87001,87002]) n;
        INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(87010),0);
        SELECT agent_claim_tree('red',pg_temp.id(87010),pg_temp.id(87030),9007199254740993);
        INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
          run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
          limits,mode,driver)
        SELECT 'red',pg_temp.id(87010+n),pg_temp.id(87000+n),pg_temp.id(87040+n),'worker','v1',
          pg_temp.id(87050+n),pg_temp.id(87010),CASE WHEN n>0 THEN pg_temp.id(87010) END,
          CASE WHEN n=0 THEN 0 ELSE 1 END,CASE WHEN n=0 THEN 'root' ELSE 'root/worker' END,
          CASE WHEN n=0 THEN ARRAY[pg_temp.id(87040)] ELSE ARRAY[pg_temp.id(87040),pg_temp.id(87040+n)] END,
          'running','lee',ARRAY['member'],'{}','explicit','automatic' FROM unnest(ARRAY[0,1,2]) n;
        INSERT INTO agent_feeds(organization,id,root_run_id) VALUES ('red',pg_temp.id(87020),pg_temp.id(87010));
        SELECT agent_start_step('red',pg_temp.id(n),pg_temp.id(87030),1,'notice',NULL,NULL,NULL,'{}')
          FROM unnest(ARRAY[87011,87012]) n;
        COMMIT;
    """)
    first = """
        SELECT (agent_finish_step('red',pg_temp.id(87012),pg_temp.id(87030),1,1,NULL,'{}','{}',
          ARRAY[ROW(pg_temp.id(87020),pg_temp.id(87062),'progress','public',pg_temp.id(87072),
            pg_temp.id(87082))::agent_feed_fact],'{}')).state='finished';
    """
    second = """
        SELECT agent_flush_journal('{}', ARRAY[ROW('red',pg_temp.id(87011),pg_temp.id(87030),1,1,NULL,
          '{}','{}',ARRAY[ROW(pg_temp.id(87020),pg_temp.id(87061),'inspect','diagnostic',pg_temp.id(87071),
            pg_temp.id(87081))::agent_feed_fact],'{}')::agent_batch_finish]);
        COMMIT;
    """
    # Rollback must neither consume a position nor make the result visible.
    subprocess.run(psql, env=env, text=True, check=True, input=connection + first + "ROLLBACK;")
    compete_for_work(psql, env, connection, first, second)
    restart()
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(step_sequence=1 AND root_run_id=pg_temp.id(87010))
          AND array_agg(position ORDER BY position)=ARRAY[1,2]::bigint[]
          AND array_agg(run_id ORDER BY position)=ARRAY[pg_temp.id(87012),pg_temp.id(87011)]
          AND array_agg(session_id ORDER BY position)=ARRAY[pg_temp.id(87002),pg_temp.id(87001)]
          AND array_agg(event_id ORDER BY position)=ARRAY[pg_temp.id(87062),pg_temp.id(87061)]
          AND array_agg(visibility ORDER BY position)=ARRAY['public','diagnostic']
          AND array_agg(payload_ref ORDER BY position)=ARRAY[pg_temp.id(87072),pg_temp.id(87071)]
          AND array_agg(provenance_ref ORDER BY position)=ARRAY[pg_temp.id(87082),pg_temp.id(87081)]
          FROM agent_feed_entries WHERE feed_id=pg_temp.id(87020)), 'one combined commit order');
        SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(event_id=pg_temp.id(87061))
          FROM agent_feed_entries WHERE feed_id=pg_temp.id(87020) AND position>1),
          'resume after the first committed event');
        SET LOCAL dream_agent.organization='blue';
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_feed_entries WHERE feed_id=pg_temp.id(87020)),
          'tenant separation on reconnect');
        COMMIT;
    """)
    fixtures = ROOT / "test/sql"
    resume = (ROOT / "priv/feed/resume.sql").read_text().strip().removesuffix(";")
    reader = connection + (fixtures / "feed_reader.sql").read_text().replace(":resume", resume)
    initial = reader + """
        SELECT count(*) WHERE pg_temp.visible_events(NULL,'public',
          ARRAY[pg_temp.id(87061),pg_temp.id(87062)])=ARRAY[pg_temp.id(87062)];
    """
    takeover = connection + (fixtures / "feed_takeover.sql").read_text()
    replay = (fixtures / "feed_reconnected.sql").read_text()
    check_stale_snapshot(psql, env, initial, takeover, replay)
    subprocess.run(psql, env=env, text=True, check=True, input=reader + replay)
    print("Verified interrupted and fresh readers across generation change and independent child commits")
    print("Verified combined feed positions across competing single and batch child writers")


def check_delivery_binding(psql, env, support):
    connection = support + """
        SET ROLE agent_runtime;
        CREATE FUNCTION pg_temp.launch(worker integer,candidate integer) RETURNS uuid LANGUAGE sql AS $$
          SELECT agent_start_delivery(ROW(pg_current_xact_id(),true,pg_temp.id(worker),'red',pg_temp.id(79001),
            pg_temp.id(79004),pg_temp.id(79005),pg_temp.id(79000),pg_temp.id(candidate),pg_temp.id(candidate+1),
            'v1','receiver','lee',ARRAY['member'],'{"depth":1,"concurrent_agents":2}','explicit')::agent_delivery_start)
        $$;
        BEGIN;
        DO $$ BEGIN PERFORM agent_use_runtime_scope(); END $$;
    """
    # Closing a connection without commit must release both the lock and provisional run.
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify(pg_temp.launch(79010,79011)=pg_temp.id(79011),'claim before disconnect');
    """)
    first = "SELECT pg_temp.launch(79020,79021)=pg_temp.id(79021);"
    second = "SELECT pg_temp.verify(pg_temp.launch(79030,79031)=pg_temp.id(79021),'one binding'); COMMIT;"
    interrupt_write(psql, env, connection, first)
    compete_for_work(psql, env, connection, first, second)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        SELECT pg_temp.verify(pg_temp.launch(79040,79041)=pg_temp.id(79021),'recover lost acknowledgement');
        SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(id=pg_temp.id(79021))
            FROM agent_runs WHERE caused_by_message=pg_temp.id(79001))
          AND (SELECT count(*)=1 FROM agent_input_processing WHERE session_id=pg_temp.id(79000))
          AND (SELECT disposition='bound' AND root_run_id=pg_temp.id(79021) FROM agent_wakeups
            WHERE trigger_id=pg_temp.id(79001) AND target_id=pg_temp.id(79004))
          AND (SELECT count(*)=1 AND bool_and(disposition='ready' AND target_id=pg_temp.id(79021))
            FROM agent_wakeups WHERE trigger_id=pg_temp.id(79004)), 'one processing receipt and runnable wake');
        COMMIT;
    """)
    def claim(server, generation):
        return f"""
            SELECT pg_temp.verify((agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id({server}),
              pg_temp.id(79021),pg_temp.id(79004),pg_temp.id(79021),pg_temp.id(79022),{generation},
              pg_temp.id({server}+1),true)::agent_work_admission,9007199254740993)).claimed_generation={generation}+1,
              'claim the committed delivery run');
        """

    subprocess.run(psql, env=env, text=True, check=True, input=connection + claim(79050, 0) + "COMMIT;")
    subprocess.run(psql, env=env, text=True, check=True, input=connection + """
        UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(79021);
        COMMIT;
    """)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + claim(79060, 1) + """
        SELECT pg_temp.verify(pg_temp.launch(79060,79062)=pg_temp.id(79021),'takeover returns original run');
        SELECT pg_temp.reject($q$SELECT agent_lock_worker('red',pg_temp.id(79021),pg_temp.id(79050),1)$q$,'55000');
        SELECT pg_temp.verify((SELECT count(*)=2 AND count(DISTINCT target_id)=1
          FROM agent_work_receipts WHERE trigger_id=pg_temp.id(79004)), 'both generations name one run');
        COMMIT;
    """)
    resume = """SELECT agent_resume_delivery('red',pg_temp.id(79004),pg_temp.id(79021),
                pg_temp.id(79060),2,pg_temp.id(79022),pg_temp.id(79063))"""
    stale = resume.replace("79060),2", "79050),1")
    wrong = resume.replace("79004", "79005")
    subprocess.run(psql, env=env, text=True, check=True, input=connection + f"""
        SELECT pg_temp.reject($q${stale}$q$,'55000');
        SELECT pg_temp.reject($q${wrong}$q$,'55000');
        {resume};
        ROLLBACK;
    """)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + f"""
        SELECT pg_temp.verify((SELECT disposition='claimed' AND claimed_generation=2 FROM agent_wakeups
          WHERE trigger_id=pg_temp.id(79004)) AND (SELECT status='ready' FROM agent_runs
          WHERE id=pg_temp.id(79021)), 'rollback preserves the successor claim');
        {resume};
        COMMIT;
    """)
    subprocess.run(psql, env=env, text=True, check=True, input=connection + f"""
        SELECT pg_temp.reject($q${resume}$q$,'55000');
        SELECT pg_temp.verify((SELECT disposition='consumed' AND claimed_generation=2 FROM agent_wakeups
          WHERE trigger_id=pg_temp.id(79004)) AND (SELECT status='running' AND run_version=pg_temp.id(79063)
          FROM agent_runs WHERE id=pg_temp.id(79021)) AND pg_temp.launch(79060,79064)=pg_temp.id(79021),
          'durable consumption and replay of one binding');
        COMMIT;
    """)
    print("Verified one delivery run across disconnect, competing dispatchers and takeover")


def check_delivery_order(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    bind = """
        UPDATE agent_deliveries SET session_id=pg_temp.id(43001)
          WHERE organization='red' AND id=pg_temp.id(43013) AND session_id IS NULL;
    """
    compete_for_work(psql, env, connection, bind + "SELECT true;", bind + "COMMIT;\n")


def check_review_decision(psql, env, support):
    def read(name):
        return support + (ROOT / f"test/sql/{name}.sql").read_text()

    def execute(name):
        subprocess.run(psql, input=read(name), text=True, env=env, check=True)

    execute("open_review_decision")
    execute("resume_review_decision")
    interrupt_write(psql, env, read("review_respondent"), """
        BEGIN;
        SELECT pg_temp.resolve_review('sam',95214,95211)='closed';
    """)
    compete_for_work(psql, env, read("review_respondent"), """
        BEGIN;
        SELECT pg_temp.resolve_review('sam',95214,95211)='closed';
    """, """
        SELECT pg_temp.verify(pg_temp.resolve_review('lee',95215,95212)='refused',
          'the losing review must not replace the selected draft');
    """)
    execute("reload_review_decision")
    print("Verified one review decision, ordered history and one committed answer across takeover")


def check_review_feedback(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    accept = """
        WITH round AS (SELECT ROW('red',pg_temp.id(44000),pg_temp.id(44100),pg_temp.id(44101),
          pg_temp.id(72),'measure-v1',pg_temp.id(44104),pg_temp.id(44200),
          '["review/round-1"]',pg_temp.id(44204),pg_temp.id(44301))::agent_review_target AS target)
        SELECT (agent_accept_review_feedback(target,pg_temp.id(401),2,pg_temp.id(44002),
          ROW(pg_current_xact_id(),true,pg_temp.id(44300),target)::agent_review_grant)).accepted_position=2
          FROM round;
    """
    interrupt_write(psql, env, connection, accept)
    compete_for_work(psql, env, connection, accept, accept + "COMMIT;\n")


def check_feedback_driver(psql, env, support):
    scope = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """

    def query(statement, **values):
        params = [arg for k, value in values.items() for arg in ("-v", f"{k}={value}")]
        return subprocess.check_output(
            [*psql, *params], env=env, text=True, input=scope + statement + "\nCOMMIT;\n"
        ).strip()

    with subprocess.Popen(["gleam", "run", "-m", "feedback_fixture"], env=env,
                          cwd=ROOT, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
        try:
            if vm.stdout.readline().strip() != "load":
                raise SystemExit("Feedback driver did not request its saved round")
            evidence = query("""
                SELECT p.organization,p.id,p.agent_ref,p.definition_version,w.id,w.session_id,
                       w.agent_ref,w.definition_version,r.id,d.result_ref,v.result_ref
                FROM agent_runs p
                JOIN agent_runs w ON w.parent_run_id=p.id AND w.organization=p.organization
                JOIN agent_runs r ON r.parent_run_id=p.id AND r.organization=p.organization
                JOIN agent_steps d ON d.run_id=w.id AND d.organization=w.organization
                JOIN agent_steps v ON v.run_id=r.id AND v.organization=r.organization
                WHERE p.id=pg_temp.id(44000) AND w.id=pg_temp.id(44100) AND r.id=pg_temp.id(44200)
                  AND d.kind='run_finished' AND v.kind='run_finished';
            """)
            vm.stdin.write(evidence + "\n")
            vm.stdin.flush()
            name, _, data = vm.stdout.readline().strip().partition(" ")
            fields = data.split("|")
            if name != "save" or fields[7] != "workflow_review":
                raise SystemExit("Unexpected feedback source")
            keys = ("tenant", "parent", "writer", "session", "agent", "pin", "draft",
                    "source", "reviewer", "step", "verdict")
            saved = query("""
                WITH requested AS (
                  SELECT ROW(:'tenant',:'parent',:'writer',:'session',:'agent',:'pin',:'draft',
                    :'reviewer',json_build_array(:'step'::text)::text,:'verdict',pg_temp.id(44301))
                    ::agent_review_target AS target, owner, generation
                  FROM agent_run_trees WHERE organization=:'tenant' AND root_run_id=:'parent'
                )
                SELECT f.writer_id,f.writer_session,f.reviewer_id,f.accepted_position
                FROM requested, LATERAL agent_accept_review_feedback(target,owner,generation,
                  pg_temp.id(44002),ROW(pg_current_xact_id(),true,pg_temp.id(44306),target)
                  ::agent_review_grant) f;
            """, **dict(zip(keys, fields, strict=True)))
            vm.stdin.write(saved + "\n")
            vm.stdin.flush()
            if vm.stdout.readline().strip() != "position 2":
                raise SystemExit("Feedback driver did not recover the original position")
        finally:
            vm.stdin.close()
        if vm.wait():
            raise SystemExit("Feedback driver failed")


def check_writer_revision(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    launch = """
        SELECT (pg_temp.launch(pg_temp.revision(44401,44204,'["writer/round-2",null]'),true,3)).child_id=pg_temp.id(44401);
    """
    compete_for_work(psql, env, connection, launch, launch + "COMMIT;\n")


def check_assignment(psql, env, helpers):
    scope = helpers + "SET ROLE fixture_writer; SET dream_agent.organization='red';\n"

    def read_row(sql):
        return subprocess.check_output(psql, env=env, text=True, input=scope + sql).strip()

    with subprocess.Popen(["gleam", "run", "-m", "assignment_fixture"], cwd=ROOT,
                          env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
        try:
            if vm.stdout.readline().strip() != "view":
                raise SystemExit("No request for reviewed assignment")
            view = read_row("""
                SELECT organization,id,version,action_ref,revision,assigned_to
                FROM agent_decisions WHERE id=pg_temp.id(10105) AND status='open';
            """)
            if read_session(vm, view) != view + "|manager|sam|on leave":
                raise SystemExit("Writer did not bind the exact displayed assignment")
            read_row((ROOT / "test/sql/commit_assignment.sql").read_text())
            receipt = read_row("""
                SELECT organization,decision_id,reviewed_version,requested_action_ref,
                    requested_revision,previous_assignee,actor,requested_assignee,effective_version
                FROM agent_decision_records WHERE id=pg_temp.id(10125) AND action='reassigned';
            """)
            if read_session(vm, receipt) != "committed " + receipt.split("|")[-1]:
                raise SystemExit("Incorrect effective assignment version")
        finally:
            vm.stdin.close()
        if vm.wait():
            raise SystemExit("Gleam assignment writer failed")
    print("Verified the reviewed transfer and its committed receipt across connections")


def check_lost_claim(psql, env, support):
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    scope = support + "SET ROLE agent_runtime; SET dream_agent.scope='runtime';\n"
    with subprocess.Popen(["gleam", "run", "-m", "claim_fixture"], cwd=ROOT, **options) as driver, \
            subprocess.Popen(psql, **options) as owner:
        try:
            if driver.stdout.readline().strip() != "target" or read_session(driver, "40011") != "reserve 40011":
                raise SystemExit("Driver did not request the remaining target")
            if read_session(driver, "40042") != "claim 40011 40042":
                raise SystemExit("Claim did not preserve the reservation")
            transaction = read_session(owner, scope + "BEGIN; SELECT pg_current_xact_id();")
            claim = """
                SELECT FROM agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id(40031),
                  pg_temp.id(40000),pg_temp.id(40011),pg_temp.id(40000),pg_temp.id(40002),2,
                  pg_temp.id(40042),true)::agent_work_admission,9007199254740993);
                COMMIT;
            """
            owner.stdin.write(claim)
            owner.stdin.close()
            if owner.wait():
                raise SystemExit("Claim transaction failed")
            # Withhold the commit result. The VM must retain the slot and avoid dispatch.
            if read_session(driver, "lost") != "unconfirmed 40042":
                raise SystemExit("Driver reused an uncertain reservation")
        finally:
            owner.stdin.close()
            driver.stdin.close()
        if driver.wait():
            raise SystemExit("Unconfirmed claim driver failed")
    # A replacement VM can inspect the original claim but has no dispatch handle.
    slot = "01940000-0000-7000-8000-000000040042"
    with subprocess.Popen(["gleam", "run", "-m", "claim_fixture"], cwd=ROOT, **options) as recovery:
        try:
            if recovery.stdout.readline().strip() != "target" or read_session(recovery, "recover") != "reservation":
                raise SystemExit("Recovery did not ask for the original reservation")
            if read_session(recovery, slot) != f"lookup {slot}":
                raise SystemExit("Recovery attempted another reservation or dispatch")
            recovered = subprocess.check_output(
                [*psql, "-v", f"claim_transaction={transaction}", "-v", f"slot={slot}"],
                env=env, text=True, input=scope + """
                    SELECT capacity_ref, claimed_generation, observed_generation
                    FROM agent_load_work_receipt(ROW(:'claim_transaction'::xid8,'red',pg_temp.id(40031),
                      pg_temp.id(40000),pg_temp.id(40011),pg_temp.id(40000),pg_temp.id(40002),2,
                      :'slot'::uuid,true)::agent_work_admission);
                    SELECT NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(40000));
                """,
            ).splitlines()
            if recovered != [f"{slot}|2|2", "t"]:
                raise SystemExit("Could not recover the exact claim without advancing manual work")
            held, generation, _observed = recovered[0].split("|")
            if read_session(recovery, held) != "generation" or read_session(recovery, generation) != f"recorded {slot} 2":
                raise SystemExit("The replacement VM lost the committed claim evidence")
        finally:
            recovery.stdin.close()
        if recovery.wait() or recovery.stdout.read().strip():
            raise SystemExit("Unexpected work after receipt lookup")
    print("Verified lost claim acknowledgement in a fresh session without manual advancement")


def check_fallback_takeover(psql, env, support, execute):
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    destination = subprocess.check_output(
        psql, env=env, text=True, input=support + "SELECT pg_temp.id(45011);"
    ).strip()
    with subprocess.Popen(["gleam", "run", "-m", "fallback_fixture"], cwd=ROOT, **options) as driver:
        try:
            if driver.stdout.readline().strip() != "destination":
                raise SystemExit("Expected fallback attempt selection")
            if read_session(driver, destination) != f"admit {destination} dream_mock orders":
                raise SystemExit("Unexpected fallback attempt, provider or model")
            check_fallback_race(psql, env, support)
            # Withhold the winner's acknowledgement until another owner recovers it.
            execute(support + (ROOT / "test/sql/reload_model_switches.sql").read_text())
            if read_session(driver, "takeover") != f"unreconciled {destination}":
                raise SystemExit("Stale fallback worker lost the attempt or sent the request")
        finally:
            driver.stdin.close()
        if driver.wait():
            raise SystemExit("Fallback driver failed")
    print("Verified lost fallback acknowledgement across takeover without a provider send")


def check_fallback_race(psql, env, support):
    connection = support + """
        SET ROLE fixture_writer;
        BEGIN;
        SET LOCAL dream_agent.organization='red';
    """
    launch = "pg_temp.admit_route(pg_temp.route('initial',45011,1),3031,1)"
    first = f"SELECT ({launch}).destination_attempt=pg_temp.id(45011);"
    second = f"SELECT pg_temp.reject($q$SELECT {launch}$q$,'23505'); COMMIT;\n"
    compete_for_work(psql, env, connection, first, second)
    print("Verified competing admissions cannot duplicate a fallback attempt")


def check_browser_race(psql, env, support):
    connection = support + """
        BEGIN;
        SET LOCAL ROLE fixture_credentials;
        DO $$ BEGIN PERFORM agent_use_mcp_principal('red','lee'); END $$;
    """
    first = "SELECT agent_consume_mcp_state(pg_temp.state_check())=pg_temp.id(47000);"
    second = "SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check())','55000'); COMMIT;\n"
    compete_for_work(psql, env, connection, first, second)
    print("Verified competing workers cannot consume the same sign-in twice")


def check_browser_workers(psql, env, support):
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    identifier = subprocess.check_output(
        psql, env=env, text=True, input=support + "SELECT pg_temp.id(47000);"
    ).strip()
    browser = subprocess.check_output(
        psql, env=env, text=True, input=support + """
            BEGIN;
            SET LOCAL ROLE fixture_credentials;
            DO $$ BEGIN PERFORM agent_use_mcp_principal('red','lee'); END $$;
            SELECT browser_session FROM agent_mcp_sign_ins WHERE sign_in_id=pg_temp.id(47000);
            COMMIT;
        """
    ).strip()
    command = ["gleam", "run", "-m", "sign_in_fixture"]

    def ready(worker):
        if worker.stdout.readline().strip() != "sign-in":
            raise SystemExit("Sign-in worker did not request the selected transaction")
        if read_session(worker, identifier) != "browser":
            raise SystemExit("Worker did not request the stored browser binding")
        if read_session(worker, browser) != "session":
            raise SystemExit("Worker did not resolve the authenticated browser")
        if read_session(worker, browser) != "session":
            raise SystemExit("Invalid state reached consumption or exchange")
        if read_session(worker, browser) != f"consume {identifier} red lee":
            raise SystemExit("Unexpected sign-in binding or exchange before consumption")

    with subprocess.Popen(command, cwd=ROOT, **options) as holder:
        try:
            ready(holder)
            with subprocess.Popen(command, cwd=ROOT, **options) as waiting:
                try:
                    ready(waiting)
                    check_browser_race(psql, env, support)
                    if read_session(waiting, "replay") != "withheld":
                        raise SystemExit("Competing return reached code exchange")
                    if read_session(holder, "committed") != "exchange https://auth.test/token":
                        raise SystemExit("Committed response used the wrong token endpoint")
                    response = '{"access_token":"synthetic","token_type":"Bearer","scope":"write read"}'
                    if read_session(holder, response) != "store grant":
                        raise SystemExit("Missing private grant or unexpected worker output")
                    if read_session(holder, "stored") != "signed in":
                        raise SystemExit("Missing private adapter receipt")
                finally:
                    waiting.stdin.close()
                if waiting.wait():
                    raise SystemExit("Rejected sign-in worker failed")
        finally:
            holder.stdin.close()
        if holder.wait():
            raise SystemExit("Committed sign-in worker failed")
    print("Verified invalid browser state leaves the sign-in pending in both VMs")
    print("Verified a single code exchange across competing browser returns in independent VMs")
    print("Verified a private token response reaches storage before the safe receipt")
    print("Verified the authenticated sign-in and granted scope set before storage")


def check_control_driver(psql, env, support):
    options = dict(text=True, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    begin = support + """
        BEGIN;
        SET LOCAL ROLE fixture_writer;
        DO $$ BEGIN PERFORM agent_use_organization('red'); END $$;
    """
    lock = """
        DO $$ BEGIN
            PERFORM FROM agent_run_trees WHERE root_run_id=pg_temp.id(30000) FOR UPDATE;
        END $$;
        SELECT run_version,coalesce(outcome->>'status',status) FROM agent_runs
          WHERE id=pg_temp.id(30000) AND session_id=pg_temp.id(30001)
            AND agent_ref=pg_temp.id(30003) AND definition_version='v1'
            AND started_by='lee' AND driver='automatic' FOR UPDATE;
    """

    def expect(actual, expected):
        if actual != expected:
            raise SystemExit(f"Run control expected {expected!r}, got {actual!r}")

    def exercise(db, vm, scenario, version, event, detail):
        expect(vm.stdout.readline().strip(), "scenario")
        expect(read_session(db, begin + "SELECT 'started';"), "started")
        expect(read_session(vm, scenario), "allow")
        expect(read_session(vm, "recorded"), "lock")
        current, status = read_session(db, lock).split("|")
        expect(read_session(vm, current), "status")
        command = read_session(vm, status)
        if scenario == "stale":
            expect(command, "rollback")
            expect(read_session(db, "ROLLBACK; SELECT 'unchanged';"), "unchanged")
            expect(read_session(vm, "aborted"), "rejected")
            return
        expect(command, f"save {current}")
        saved = read_session(db, f"""
            WITH change AS (
              SELECT ROW('red',pg_temp.id(30000),'{current}','{scenario}',
                pg_temp.id({detail}))::agent_control_request AS request
            )
            SELECT (agent_control_run(request,ROW(pg_current_xact_id(),
              ROW('red','lee',NULL,'{{}}')::agent_respondent,request,'allow',pg_temp.id(30091)),
              pg_temp.id(30080),2,pg_temp.id({version}),pg_temp.id({event}))).run_version
            FROM change;
        """)
        expect(read_session(vm, saved), "commit")
        expect(read_session(db, "COMMIT; SELECT 'committed';"), "committed")
        response = read_session(vm, "committed")
        if scenario == "cancel":
            expect(response, "stopped")
            response = read_session(vm, "confirmed")
        expect(response, "applied")

    for case in [("cancel", 30101, 30102, 30090), ("stale", None, None, None),
                 ("resume", 30103, 30104, 30092)]:
        with subprocess.Popen(psql, **options) as db, subprocess.Popen(
            ["gleam", "run", "-m", "control_fixture"], cwd=ROOT, **options
        ) as vm:
            try:
                exercise(db, vm, *case)
                expect(vm.wait(), 0)
            finally:
                if vm.poll() is None:
                    vm.kill()
                db.stdin.close()
        expect(db.returncode, 0)
    subprocess.run(psql, text=True, env=env, check=True, input=begin + """
        SELECT pg_temp.verify((SELECT status='ready' AND outcome IS NULL
          AND run_version=pg_temp.id(30103) FROM agent_runs WHERE id=pg_temp.id(30000))
          AND (SELECT count(*)=4 FROM agent_run_controls WHERE run_id=pg_temp.id(30000))
          AND (SELECT count(*)=2 FROM agent_audit WHERE run_id=pg_temp.id(30000)
            AND actor='lee' AND (id,event) IN ((pg_temp.id(30102),'run.cancel'),
                                               (pg_temp.id(30104),'run.resume'))),
          'cancel and resume without a stale write or automatic dispatch');
        COMMIT;
    """)
    print("Verified worker exit after acknowledged PostgreSQL cancellation")
    print("Verified run control across fresh VMs with stale snapshot rejection and durable audit")


def check_memory_search(psql, env, support, execute):
    directory = ROOT / "priv/memory"
    capability = (directory / "capability.sql").read_text()
    def query(statement):
        return subprocess.check_output(psql, input=statement, text=True, env=env).strip()
    if query(capability) != "f" or query("SELECT to_regclass('agent_memory_entries') IS NULL") != "t":
        raise SystemExit("Unexpected eager memory setup")
    if query("SELECT EXISTS(SELECT FROM pg_available_extensions WHERE name='vector')") != "t":
        print("Verified missing pgvector. Vector integration needs a server with the extension available.")
        return
    install = (directory / "install.sql").read_text()
    search = (directory / "search.sql").read_text()
    exercise = (ROOT / "test/sql/memory_search.sql").read_text().replace(":query", search)
    exercise = exercise.replace(":removal", (directory / "forget.sql").read_text())
    restored = (ROOT / "test/sql/mixed_restore.sql").read_text()
    restored = restored.replace(":resume", (ROOT / "priv/feed/resume.sql").read_text().strip().removesuffix(";"))
    exercise = exercise.replace(":restore", restored)
    execute(support + "BEGIN; CREATE EXTENSION vector; " +
            "SELECT pg_temp.verify(vector_available,'pgvector detected') FROM (" +
            capability.strip().removesuffix(";") + ") v; SET LOCAL ROLE fixture_migrator;" +
            install + install + exercise + "ROLLBACK;")


def check_workflow_migration(psql, env, support):
    connection = support + (ROOT / "test/sql/migration_support.sql").read_text() + """
        SET ROLE fixture_writer;
        SET dream_agent.organization='red';
    """
    migrate = "SELECT (pg_temp.migrate_pause(20024,98001,98002,2,true,20010)).status='waiting';"
    resume = """
        WITH changed AS (UPDATE agent_runs SET status='ready',run_version=pg_temp.id(98003)
          WHERE organization='red' AND id=pg_temp.id(20000) AND status='waiting'
            AND run_version=pg_temp.id(20024) RETURNING id)
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM changed),'stale resume rejected');
    """
    interrupt_write(psql, env, connection, "BEGIN; " + migrate)
    compete_for_work(psql, env, connection, "BEGIN; " + migrate, resume + """
        SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(s.result_ref=pg_temp.id(20008)
          AND r.definition_version='replacement' AND r.run_version=t.resulting_version
          AND r.status='waiting' AND d.disposition_ref=pg_temp.id(20025))
          FROM agent_definition_transitions t
          JOIN agent_runs r ON (r.organization,r.id)=(t.organization,t.run_id)
          JOIN agent_definition_receipts l ON (l.organization,l.transition_id)=(t.organization,t.id)
          JOIN agent_steps s ON (s.organization,s.run_id,s.session_id,s.sequence)=
             (l.organization,l.run_id,l.session_id,l.sequence)
          JOIN agent_definition_reviews d ON (d.organization,d.transition_id)=(t.organization,t.id)
          WHERE t.id=pg_temp.id(98002)), 'one migration, original receipt and approval disposition');
    """)
    compete_for_work(psql, env, connection, """
        BEGIN;
        UPDATE agent_runs SET status='ready',run_version=pg_temp.id(98004)
          WHERE organization='red' AND id=pg_temp.id(20000) AND status='waiting'
            AND run_version=pg_temp.id(98001) RETURNING true;
    """, """
        SELECT pg_temp.reject('SELECT pg_temp.migrate_pause(98001,98005,98006,2,true,20010)','55000');
        SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_definition_transitions
          WHERE id=pg_temp.id(98006)), 'winning resume prevents migration');
    """)
    print("Verified migration and resume in both lock orders with original receipt and disposition")


def check_schema(psql, env, restart, load_runs):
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
    mail_support = support + (ROOT / "test/sql/team_mail_support.sql").read_text()
    versions = []
    for file, (up, _) in zip(files, migrations, strict=True):
        migrate(up)
        helpers = mail_support if file.name == "36_team_mail.sql" else support
        if file.name == "10_journal_batches.sql":
            helpers += (ROOT / "test/sql/batch_support.sql").read_text()
        if file.name == "57_model_switches.sql":
            helpers += (ROOT / "test/sql/model_switch_support.sql").read_text()
        if file.name == "59_mcp_sign_ins.sql":
            helpers += (ROOT / "test/sql/sign_in_support.sql").read_text()
        if file.name == "23_reassign_decisions.sql":
            helpers += (ROOT / "test/sql/assignment_support.sql").read_text()
        if file.name == "98_workflow_migration.sql":
            helpers += (ROOT / "test/sql/migration_support.sql").read_text()
        execute(helpers + (ROOT / "test/sql" / file.name).read_text())
        if file.name == "20_save_answers.sql":
            execute(support + (ROOT / "test/sql/open_policy_runs.sql").read_text())
        if file.name == "23_reassign_decisions.sql":
            check_assignment(psql, env, helpers)
        if file == files[0]:
            migrate(grant)
        versions.append(read_runtime_version(psql, env))
        if file.name == "10_journal_batches.sql":
            check_journal_batches(psql, env, helpers)
        if file.name == "4_journal_transactions.sql":
            check_writer_locks(psql, env, support)
        if file.name == "7_driver_state.sql":
            execute(support + (ROOT / "test/sql/reload_driver.sql").read_text())
        if file.name == "15_exposure_terms.sql":
            execute(support + (ROOT / "test/sql/child_budget.sql").read_text())
            execute(support + (ROOT / "test/sql/reload_budget.sql").read_text())
    execute(support + (ROOT / "test/sql/interleave_before_wait.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_recovery.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_report.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_opening.sql").read_text())
    check_mcp_inputs(psql, env, support)
    late = (ROOT / "test/sql/late_evidence.sql").read_text()
    late = late.replace(":resume", (ROOT / "priv/feed/resume.sql").read_text())
    execute(support + late + (ROOT / "test/sql/reload_mcp_tasks.sql").read_text())
    check_competing_decisions(psql, env, support)
    check_competing_park(psql, env, support)
    check_helper_admission(psql, env, support)
    check_wakeup_listener(psql, env, support)
    check_live_reviewer(psql, env, support)
    check_policy_runs(psql, env, support)
    check_escalation_races(psql, env, support)
    check_sponsor_status(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_timers.sql").read_text())
    check_timer_races(psql, env, support)
    check_lease_renewal(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_assignment.sql").read_text())
    execute(support + (ROOT / "test/sql/decision_audit.sql").read_text())
    execute(support + (ROOT / "test/sql/conversation_view.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_audience.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_rules.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_workflow.sql").read_text())
    check_group_closure(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_fork.sql").read_text())
    # The route choice, pending revision and paused definition now have
    # committed keys. Read them only after reopening the fixture cluster.
    restart()
    execute(support + (ROOT / "test/sql/reload_definition_history.sql").read_text())
    check_workflow_migration(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_helper_messages.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_workflow_routes.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_workflow_observations.sql").read_text())
    check_review_decision(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_team_tasks.sql").read_text())
    execute(mail_support + (ROOT / "test/sql/reload_team_mail.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_runtime_drain.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_process_recovery.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_stand_in_grants.sql").read_text())
    execute(support + late + (ROOT / "test/sql/reload_run_control.sql").read_text())
    execute(support + late + (ROOT / "test/sql/payment_replay.sql").read_text())
    check_control_driver(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_session_order.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_live_evaluation.sql").read_text())
    check_publication_race(psql, env, support)
    check_schedule_race(psql, env, support)
    restart()
    execute(support + (ROOT / "test/sql/reload_atomic_publication.sql").read_text())
    check_message_history(execute, support)
    compete_for_work(
        psql, env, support + "SET ROLE fixture_writer; SET dream_agent.organization='red';",
        "BEGIN; DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(2001) RETURNING true;",
        "WITH removed AS (DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(2001) RETURNING *) "
        "SELECT pg_temp.verify(NOT EXISTS(SELECT FROM removed),'no duplicate removal');",
    )
    execute(support + (ROOT / "test/sql/reload_content_records.sql").read_text())
    events = (ROOT / "test/sql/event_content.sql").read_text()
    execute(support + events.replace(":resume", (ROOT / "priv/feed/resume.sql").read_text()))
    check_claim_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_claim_tree.sql").read_text())
    check_input_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_input_positions.sql").read_text())
    check_driver_ownership(psql, env, support)
    check_completion_race(psql, env, support)
    execute(support + (ROOT / "test/sql/batch_support.sql").read_text() + (ROOT / "test/sql/reload_complete_run.sql").read_text())
    check_dispatch_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_dispatch_fence.sql").read_text())
    check_session_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_session_request.sql").read_text())
    check_missed_wake_race(psql, env, support)
    check_park_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_park_tree.sql").read_text())
    check_slot_race(psql, env, support)
    check_start_race(psql, env, support)
    check_manual_race(psql, env, support)
    original_transaction = check_work_race(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_eligible_work.sql").read_text())
    subprocess.run([*psql, "-v", f"original_transaction={original_transaction}"],
                   input=support + (ROOT / "test/sql/reload_work_receipts.sql").read_text(),
                   text=True, env=env, check=True)
    check_lost_claim(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_claimed_work.sql").read_text())
    compete_for_work(
        psql, env, support + "SET ROLE fixture_writer; SET dream_agent.organization='red';",
        "BEGIN; SELECT (agent_start_action_attempt('red',pg_temp.id(69000),pg_temp.id(69003),1,"
        "pg_temp.id(69002),pg_temp.id(69040),pg_temp.id(69052),pg_temp.id(69032),pg_temp.id(69070),"
        "'revised')).attempt_id=pg_temp.id(69070);",
        "SELECT pg_temp.reject($q$SELECT agent_start_action_attempt('red',pg_temp.id(69010),"
        "pg_temp.id(69013),1,pg_temp.id(69012),pg_temp.id(69040),pg_temp.id(69052),"
        "pg_temp.id(69032),pg_temp.id(69070),'contender')$q$,'23505');",
    )
    execute(support + (ROOT / "test/sql/reload_action_attempts.sql").read_text())
    switches = support + (ROOT / "test/sql/model_switch_support.sql").read_text()
    check_fallback_takeover(psql, env, switches, execute)
    execute(support + (ROOT / "test/sql/reload_mcp_credentials.sql").read_text())
    browser = support + (ROOT / "test/sql/sign_in_support.sql").read_text()
    check_browser_workers(psql, env, browser)
    execute(browser + (ROOT / "test/sql/reload_mcp_sign_ins.sql").read_text())
    settlement = support + (ROOT / "test/sql/settlement_support.sql").read_text()
    execute(settlement + (ROOT / "test/sql/uncertain_usage.sql").read_text())
    compete_for_work(
        psql, env, settlement + "BEGIN; SET LOCAL ROLE fixture_writer; SET LOCAL dream_agent.organization='red';",
        "SELECT (pg_temp.settle(48020,1300,'credits-v2',3032,2)).id=pg_temp.id(48020);",
        "SELECT pg_temp.verify((pg_temp.settle(48021,1300,'credits-v2',3032,2)).id=pg_temp.id(48020),"
        "'concurrent settlement returns the original receipt'); COMMIT;",
    )
    execute(settlement + (ROOT / "test/sql/reload_usage_settlement.sql").read_text())
    check_budget_race(psql, env, support)
    check_memory_search(psql, env, support, execute)
    execute(support + (ROOT / "test/sql/tenant_rollback.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_tenant_rollback.sql").read_text())
    check_provider_ledger(psql, env, support, execute)
    execute(support + (ROOT / "test/sql/reload_shared_budget.sql").read_text())
    check_remote_wait(psql, env, support)
    execute(support + (ROOT / "test/sql/finish_after_pause.sql").read_text())
    execute(support + (ROOT / "test/sql/observe_completion.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_wait_history.sql").read_text())
    check_delivery_order(psql, env, support)
    check_delivery_binding(psql, env, support)
    check_combined_feed(psql, env, support, restart)
    execute(support + (ROOT / "test/sql/reload_pending_order.sql").read_text())
    check_message_caps(psql, env, support)
    check_subject_resolution(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_delivery_order.sql").read_text())
    _, discovery = subprocess.check_output(
        ["gleam", "run", "-m", "wakeup_fixture"], cwd=ROOT, env=env, text=True
    ).splitlines()
    recovery = (ROOT / "test/sql/reload_reserved_claim.sql").read_text()
    execute(support + recovery.replace(":discovery", discovery))
    check_review_feedback(psql, env, support)
    check_feedback_driver(psql, env, support)
    execute(support + (ROOT / "test/sql/reload_review_feedback.sql").read_text())
    check_feedback_driver(psql, env, support)
    print("Verified feedback receipt through fresh VMs before and after takeover")
    revision = support + (ROOT / "test/sql/revision_target.sql").read_text()
    execute(revision + (ROOT / "test/sql/prepare_revision.sql").read_text())
    check_writer_revision(psql, env, revision)
    execute(revision + (ROOT / "test/sql/reload_revision.sql").read_text())
    execute(support + (ROOT / "test/sql/reconnect_waiters.sql").read_text())
    check_competing_grants(psql, env, support)
    check_standing_revocation(psql, env, support)
    check_competing_exits(psql, env, support)
    check_competing_drain(psql, env, support)
    check_competing_team_mail(psql, env, mail_support)
    check_competing_team_claims(psql, env, support)
    check_competing_helper_message(psql, env, support)
    execute(support + (ROOT / "test/sql/helper_questions.sql").read_text())
    execute(support + (ROOT / "test/sql/reload_helper_questions.sql").read_text())
    execute(support + (ROOT / "test/sql/journal_scope.sql").read_text())
    check_protected_outputs(psql, env, support)
    check_organization_rules(psql, env, support)
    check_model_step(psql, env, support)
    check_crash_boundaries(psql, env, support, read_session)
    check_stage_recovery(env)
    check_refund(psql, env, support, read_session)
    if load_runs is not None:
        measure_journal(psql, env, support, load_runs)
        measure_budget(psql, env, support, load_runs)
    for file, (_, down) in zip(reversed(files), reversed(migrations), strict=True):
        migrate(down)
        if file != files[0]:  # The first migration owns the version table.
            versions.append(read_runtime_version(psql, env))
    execute((ROOT / "test/sql/removed.sql").read_text())
    for up, _ in migrations:
        migrate(up)
    migrate(grant)
    versions.append(read_runtime_version(psql, env))
    check_runtime_versions(versions, files, env, psql)
    print("PostgreSQL migrations applied, reversed and reapplied successfully")


def configure_fixture_logging(env):
    # Every VM uses stdout as a protocol channel. Keep OTP diagnostics
    # visible on stderr, including reports emitted before main starts.
    flags = "-kernel logger [{handler,default,logger_std_h,#{config=>#{type=>standard_error}}}]"
    env["ERL_AFLAGS"] = (env.get("ERL_AFLAGS", "") + " " + flags).strip()
    probe = subprocess.run(
        ["erl", "-noshell", "-eval",
         'logger:notice("fixture diagnostic"),io:format("target~n"),init:stop().'],
        env=env, text=True, capture_output=True, check=True,
    )
    if probe.stdout != "target\n" or "fixture diagnostic" not in probe.stderr:
        raise SystemExit(f"Expected separate VM diagnostics, got {probe.stdout!r}, {probe.stderr!r}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--load-runs", type=int, help="also measure this workload in the private fixture")
    load_runs = parser.parse_args().load_runs
    if load_runs is not None and load_runs <= 0:
        parser.error("a load run needs work to measure")
    tools = server_tools()
    env = {name: value for name, value in os.environ.items() if not name.startswith("PG")}
    configure_fixture_logging(env)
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
            def restart():
                subprocess.run([*control, "-l", log, "-o", f"-h '' -k {root}", "restart"],
                               env=env, check=True)

            check_schema([tools / "psql", "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1",
                          "-h", root, "-U", "fixture_owner", "-d", "postgres"], env, restart, load_runs)
        except subprocess.CalledProcessError:
            if log.exists():
                print(log.read_text())
            raise
        finally:
            if (data / "postmaster.pid").exists():
                subprocess.run([*control, "stop"], env=env, check=True)


if __name__ == "__main__":
    main()
