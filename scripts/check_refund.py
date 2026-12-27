"""Hold the original connection until the replacement owner is durable."""

from contextlib import closing, contextmanager
from pathlib import Path
import sqlite3
import subprocess

from check_crash import SCOPE, require

ROOT = Path(__file__).resolve().parents[1]


FINISH = """
 SELECT (agent_finish_step('red',pg_temp.id(:n),pg_temp.id(:n+3),1,2,pg_temp.id(:n+5),
   '{}','{}','{}','{}')).state;
"""


def lookup(env, ledger, action, revision, mode):
    with subprocess.Popen(["gleam", "run", "-m", "refund_fixture"], cwd=ROOT, env=env,
                          text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
        try:
            require(vm.stdout.readline().strip(), "action")
            vm.stdin.write(f"{action}|{revision}|{mode}\n")
            vm.stdin.flush()
            if mode != "unsupported":
                line = vm.stdout.readline().strip()
                require(line, f"lookup {action}|{revision}")
                row = ledger.execute("SELECT receipt FROM payments WHERE action=? AND revision=?",
                                     (action, revision)).fetchone()
                vm.stdin.write((row[0] if row else "missing") + "\n")
                vm.stdin.flush()
            result = vm.stdout.read().strip()
            require(vm.wait(), 0)
            return result
        finally:
            if vm.poll() is None:
                vm.kill()


@contextmanager
def scripted_agent(env):
    with subprocess.Popen(["gleam", "run", "-m", "refund_agent"], cwd=ROOT, env=env,
                          text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
        try:
            require(vm.stdout.readline().strip(), "input")
            yield vm
        finally:
            if vm.poll() is None:
                vm.kill()


def reply(vm, result):
    vm.stdin.write(result + "\n")
    vm.stdin.flush()
    return vm.stdout.readline().strip()


def check_refund(psql, env, support, read):
    # Clone before opening the decision. Both review paths must use the
    # same business action without inheriting the other run's receipts.
    subprocess.run([*psql[:-1], "template1", "-c",
                    "CREATE DATABASE refund_policy TEMPLATE postgres"], env=env, check=True)
    role = run_case(psql, env, support, read, "false")
    policy = run_case([*psql[:-1], "refund_policy"], env, support, read, "true")
    require(policy, role)


def run_case(psql, env, support, read, policy):
    args = [*psql, "-v", "n=99600", "-v", f"policy={policy}"]

    def query(statement, **values):
        bindings = [part for key, value in values.items() for part in ("-v", f"{key}={value}")]
        return subprocess.check_output([*args, *bindings], input=support + SCOPE + statement + "\nCOMMIT;",
                                       env=env, text=True).strip()

    setup = (ROOT / "test/sql/crash_boundary.sql").read_text()
    subprocess.run(args, env=env, input=support + setup.replace("pg_temp.id(:n+2)", "pg_temp.id(99642)"), text=True, check=True, stdout=subprocess.DEVNULL)
    query((ROOT / "test/sql/refund_input.sql").read_text())
    with scripted_agent(env) as vm:
        request = query("SELECT convert_from(body,'UTF8') FROM agent_content_bodies WHERE reference=pg_temp.id(99620);")
        require(reply(vm, request), "refund 1182")
        return recover(query, args, env, support, read, policy, vm)


def recover(query, args, env, support, read, policy, vm):
    query((ROOT / "test/sql/refund_review.sql").read_text())
    query((ROOT / "test/sql/refund_reconnect.sql").read_text())
    dispatch = (ROOT / "test/sql/refund_dispatch.sql").read_text()
    action, revision, receipt = query("SELECT pg_temp.id(:n+6),pg_temp.id(:n+7),pg_temp.id(:n+10);").split("|")
    with closing(sqlite3.connect(":memory:")) as ledger:
        ledger.execute("CREATE TABLE payments(action,revision,receipt)")
        ledger.execute("CREATE TABLE emails(action,outcome)")
        with subprocess.Popen(args, env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as first:
            try:
                require(read(first, support + SCOPE + dispatch), action)
                require(read(first, "COMMIT; SELECT 'sent';"), "sent")
                with ledger:
                    ledger.execute("INSERT INTO payments VALUES (?,?,?)", (action, revision, receipt))
                # The response is lost. A cannot even see the lookup result.
                require(query("""
                    UPDATE agent_run_trees SET lease_until='-infinity' WHERE root_run_id=pg_temp.id(:n);
                    SELECT (agent_claim_tree('red',pg_temp.id(:n),pg_temp.id(:n+9),9007199254740993)).generation;
                """), "2")
                snapshot = query(SNAPSHOT)
                stale = FINISH.replace(":n", "99600").strip().removesuffix(";")
                require(read(first, SCOPE + "DO $$ BEGIN PERFORM pg_temp.reject($q$" + stale +
                             "$q$,'55000'); END $$; COMMIT; SELECT 'rejected';"), "rejected")
                require(query(SNAPSHOT), snapshot)
            finally:
                first.stdin.close()
        require(first.returncode, 0)
        require(query("SELECT state,result_ref IS NULL FROM agent_steps WHERE run_id=pg_temp.id(:n) AND sequence=2;"),
                "started|t")
        require(lookup(env, ledger, action, revision, "unsupported"), "unsupported")
        with closing(sqlite3.connect(":memory:")) as offline:
            offline.execute("CREATE TABLE payments(action,revision,receipt)")
            require(lookup(env, offline, action, revision, "read"), "inconclusive")
        require(query(SNAPSHOT), snapshot)
        require(ledger.execute("SELECT * FROM payments").fetchall(), [(action, revision, receipt)])
        require(query("SELECT count(*) FROM agent_action_evidence WHERE action_ref=pg_temp.id(:n+6);"), "0")
        require(lookup(env, ledger, action, revision, "read"), "confirmed " + receipt)
        complete(query, ledger, receipt, vm)
        checked = reply(vm, ledger.execute("SELECT outcome FROM emails").fetchone()[0])
        require(checked, "Refund confirmed. Confirmation email failed.")
        require(vm.wait(), 0)
        require(ledger.execute("SELECT * FROM payments").fetchall(), [(action, revision, receipt)])
    query((ROOT / "test/sql/refund_outcome.sql").read_text(), checked=checked)
    require(query((ROOT / "test/sql/refund_trace.sql").read_text()),
            f"completed|partially_achieved|achieved,unmet|{action}|{receipt}")
    print("Verified one refund, lost receipt, ownership transfer, delayed writer refusal and failed email", policy)
    return action, revision, receipt


SNAPSHOT = """
 SELECT jsonb_build_array(
 (SELECT jsonb_agg(to_jsonb(s)) FROM agent_steps s WHERE run_id=pg_temp.id(:n)),
 (SELECT jsonb_agg(to_jsonb(e)) FROM agent_feed_entries e WHERE run_id=pg_temp.id(:n)),
 (SELECT jsonb_agg(to_jsonb(u)) FROM agent_usage u WHERE run_id=pg_temp.id(:n)),
 (SELECT jsonb_agg(to_jsonb(a)) FROM agent_action_attempts a WHERE run_id=pg_temp.id(:n)));
"""


def complete(query, ledger, receipt, vm):
    require(query("""
        INSERT INTO agent_audit(id,organization,run_id,actor,agent_refs,event,target,outcome)
          VALUES(pg_temp.id(:n+18),'red',pg_temp.id(:n),'successor','{}','ownership.rejected',
                 pg_temp.id(:n+3)::text,'stale');
        INSERT INTO agent_content_bodies VALUES
          ('red',:'receipt','provider receipt'),('red',pg_temp.id(:n+11),'send confirmation'),
          ('red',pg_temp.id(:n+12),'email failed');
        SELECT (agent_save_action_evidence(ROW('red',pg_temp.id(:n+9),:'receipt',pg_temp.id(:n+17),
          pg_temp.id(:n+6),pg_temp.id(:n+7),NULL,now(),pg_temp.id(:n+5),
          :'receipt')::agent_action_evidence)).receipt_ref;
    """, receipt=receipt), receipt)
    require(query(FINISH.replace("pg_temp.id(:n+3),1,2", "pg_temp.id(:n+9),2,2")), "finished")
    require(reply(vm, "confirmed"), "email 1182")
    email = query("""
        INSERT INTO agent_action_revisions VALUES
          ('red',pg_temp.id(:n+13),pg_temp.id(:n+14),pg_temp.id(:n+11));
        SELECT (agent_start_action_attempt('red',pg_temp.id(:n),pg_temp.id(:n+9),2,pg_temp.id(:n+2),
          pg_temp.id(:n+13),pg_temp.id(:n+14),pg_temp.id(:n+11),pg_temp.id(:n+15),'mail')).action_ref;
    """)
    with ledger:
        ledger.execute("INSERT INTO emails VALUES (?, 'failed')", (email,))
    require(ledger.execute("SELECT * FROM emails").fetchall(), [(email, "failed")])
    require(query("""
        SELECT (agent_finish_step('red',pg_temp.id(:n),pg_temp.id(:n+9),2,3,pg_temp.id(:n+12),
          '{}','{}','{}','{}')).state;
    """), "finished")
    require(query("""
        SELECT count(*),count(DISTINCT action_ref),array_agg(generation ORDER BY sequence)
        FROM agent_tool_dispatches WHERE run_id=pg_temp.id(:n);
    """), "2|2|{1,2}")
