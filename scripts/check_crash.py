"""Named process and VM interruptions against an isolated step journal."""

from pathlib import Path
import sqlite3
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SCOPE = "BEGIN; SET LOCAL ROLE fixture_writer; SET LOCAL dream_agent.organization='red';"
START = """
 SELECT (agent_start_action_attempt('red',pg_temp.id(:n),pg_temp.id(:n+3),1,pg_temp.id(:n+2),
   pg_temp.id(:n+6),pg_temp.id(:n+7),pg_temp.id(:n+4),pg_temp.id(:n+8),'wire')).action_ref;
"""
FINISH = """
 SELECT (agent_finish_step('red',pg_temp.id(:n),pg_temp.id(:n+3),1,1,pg_temp.id(:n+5),
   '{}','{}','{}','{}')).state;
"""
BOUNDARIES = ("start", "commit start", "apply", "finish", "commit finish")


def require(actual, expected):
    if actual != expected:
        raise SystemExit(f"Crash fixture expected {expected!r}, observed {actual!r}")


def advance(database, destination, read, phase, action):
    if phase == "start":
        require(read(database, SCOPE + START), action)
    elif phase == "commit start":
        require(read(database, "COMMIT; SELECT 'dispatched';"), "dispatched")
    elif phase == "apply":
        with destination:
            destination.execute("INSERT INTO effects VALUES (?)", (action,))
    elif phase == "finish":
        require(read(database, SCOPE + FINISH), "finished")
    else:
        require(read(database, "COMMIT; SELECT 'recorded';"), "recorded")


def interrupt(psql, env, read, support, destination, action, mode, boundary):
    options = dict(env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with subprocess.Popen(psql, **options) as db, subprocess.Popen(
        ["gleam", "run", "-m", "crash_fixture"], cwd=ROOT, **options
    ) as vm:
        try:
            require(vm.stdout.readline().strip(), "probe")
            isolation = read(db, support + """
                BEGIN;
                SET LOCAL ROLE fixture_migrator;
                GRANT SELECT, INSERT ON agent_sessions TO agent_runtime;
                SET LOCAL ROLE agent_runtime;
                SELECT agent_probe_isolation('01940000-0000-7000-8000-000000016001');
                ROLLBACK;
            """)
            command = read(vm, isolation)
            for phase in BOUNDARIES:
                require(command, phase)
                advance(db, destination, read, phase, action)
                if phase == boundary:
                    vm.stdin.write(mode + "\n")
                    vm.stdin.flush()
                    require(vm.stdout.read(), "worker stopped\n" if mode == "worker" else "")
                    require(vm.wait(), 0)
                    break
                command = read(vm, "continue")
        finally:
            db.stdin.close()
            if vm.poll() is None:
                vm.kill()
    require(db.returncode, 0)


def check_crash_boundaries(psql, env, support, read):
    setup = (ROOT / "test/sql/crash_boundary.sql").read_text()
    with sqlite3.connect(":memory:") as destination:
        destination.execute("CREATE TABLE effects(action TEXT)")
        for index, (mode, phase) in enumerate((m, p) for m in ("worker", "runtime") for p in BOUNDARIES):
            args = [*psql, "-v", f"n={99500 + index * 10}"]

            def query(statement):
                return subprocess.check_output(args, input=support + SCOPE + statement + "\nCOMMIT;",
                                               text=True, env=env).strip()

            subprocess.run(args, env=env, input=support + setup, text=True, check=True,
                           stdout=subprocess.DEVNULL)
            action = query("SELECT pg_temp.id(:n+6);")
            interrupt(args, env, read, support, destination, action, mode, phase)
            saved = query("""
                SELECT coalesce((SELECT state FROM agent_steps WHERE run_id=pg_temp.id(:n)), 'absent');
            """)
            expected = {"start": "absent", "commit finish": "finished"}.get(phase, "started")
            require(saved, expected)
            effects = destination.execute("SELECT action FROM effects WHERE action=?", (action,)).fetchall()
            applied = phase in ("apply", "finish", "commit finish")
            require(effects, [(action,)] if applied else [])
            reconcile(query, saved, effects)
            require(destination.execute("SELECT action FROM effects WHERE action=?", (action,)).fetchall(), effects)
    print("Verified run and runtime interruption at start, dispatch, effect, result and commit")


def reconcile(query, saved, effects):
    require(query("""
        UPDATE agent_run_trees SET lease_until='-infinity' WHERE root_run_id=pg_temp.id(:n);
        SELECT (agent_claim_tree('red',pg_temp.id(:n),pg_temp.id(:n+9),9007199254740993)).generation;
    """), "2")
    inventory = """
        SELECT (SELECT count(*) FROM agent_tool_dispatches WHERE run_id=pg_temp.id(:n)),
               (SELECT count(*) FROM agent_action_attempts WHERE run_id=pg_temp.id(:n)),
               (SELECT count(*) FROM agent_steps WHERE run_id=pg_temp.id(:n) AND state='finished'
                 AND result_ref=pg_temp.id(:n+5));
    """
    if saved == "absent":
        require(query(inventory), "0|0|0")
        return
    if saved == "finished":
        require(query(inventory), "1|1|1")
        return
    require(query(inventory), "1|1|0")
    if not effects:
        return
    require(query("""
        SELECT (agent_save_action_evidence(ROW('red',pg_temp.id(:n+9),pg_temp.id(:n+6),
          pg_temp.id(:n+8),pg_temp.id(:n+6),pg_temp.id(:n+7),NULL,now(),pg_temp.id(:n+5),
          pg_temp.id(:n+5))::agent_action_evidence)).action_ref;
    """), effects[0][0])
    require(query(FINISH.replace("pg_temp.id(:n+3),1,1", "pg_temp.id(:n+9),2,1")), "finished")
    require(query(inventory), "1|1|1")
