"""Compile each design example and its individual fault as a downstream user."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib

ROOT = Path(__file__).resolve().parents[1]
CONSUMER = ROOT / "scripts/consumer"

# One mutation per row in the workflow design. No invalid Gleam is checked in.
CASES = (
    ("wrong stored item", "note: String) -> String", "note: Int) -> String",
     ("Type mismatch", "String", "Int")),
    ("missing stage", "fn initial_stage() {\n  review()",
     "fn initial_stage() {\n  missing_reviewer()", ("Unknown variable", "missing_reviewer")),
    ("incompatible merger", "merger: AgentBinding(Nil, List(Findings), String),\n"
     "  codec: Definition(List(Findings), String)",
     "merger: AgentBinding(Nil, Design, String),\n  codec: Definition(Design, String)",
     ("Type mismatch", "List(Findings)", "Design")),
    ("map over scalar", "fn map_reports(\n  checks: Agent(Nil, String, List(Findings))",
     "fn map_reports(\n  checks: Agent(Nil, String, Findings)",
     ("Type mismatch", "List(Findings)", "Findings")),
    ("different ballot types", "second: Voter(Nil, String, Decision, String)",
     "second: Voter(Nil, String, Int, String)", ("Type mismatch", "Decision", "Int")),
    ("string veto", "veto: [Escalate]", 'veto: ["escalte"]',
     ("Type mismatch", "Decision", "String")),
    ("wrong publication", "channel: Topic(String)", "channel: Topic(Design)",
     ("Type mismatch", "Topic(String)", "Topic(Design)")),
    ("wrong subscription", "incoming: Topic(String)", "incoming: Topic(Findings)",
     ("Type mismatch", "Topic(String)", "Topic(Findings)")),
    ("missing route", "      Escalate -> escalated\n", "", ("Inexhaustive", "Escalate")),
)


def packages(root):
    with (root / "manifest.toml").open("rb") as source:
        return {item["name"]: item for item in tomllib.load(source)["packages"]}


def check_graph(consumer):
    runtime = packages(ROOT)
    graph = packages(consumer)
    agent = graph.pop("dream_agent")
    if agent["source"] != "local" or (consumer / agent["path"]).resolve() != ROOT:
        raise SystemExit("The consumer must use the current Dream Agent checkout")
    for name, source in graph.items():
        if source != runtime.get(name):
            raise SystemExit(f"Consumer source differs from the package lock for {name}")


def check(consumer, name, markers):
    result = subprocess.run(["gleam", "check"], cwd=consumer, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    output = result.stdout
    if not markers:
        if result.returncode or "warning:" in output:
            raise SystemExit(f"Valid workflow examples failed\n{output}")
    elif (not result.returncode or "workflow_consumer_test.gleam:" not in output
          or not all(marker in output for marker in markers)):
        raise SystemExit(f"Unexpected result for {name}\n{output}")
    print(f"Verified {name}")


def main():
    check_graph(CONSUMER)
    subprocess.run(["gleam", "format", "--check", "src", "test"], cwd=CONSUMER, check=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as temp:
        consumer = Path(temp)
        for lock in ("manifest.toml", "gleam.toml"):
            shutil.copy2(CONSUMER / lock, consumer / lock)
        for folder in ("src", "test"):
            shutil.copytree(CONSUMER / folder, consumer / folder)
        shutil.copytree(ROOT / "build/packages", consumer / "build/packages")
        check_graph(consumer)
        # Use the same source files that dream_snippets checks in the guides.
        # Compiling in the consumer catches accidental reliance on test modules.
        for module in ("first_plan", "named_definition", "local_runtime", "managed_step"):
            shutil.copy2(ROOT / "test/snippets" / f"{module}.gleam", consumer / "src")
        check(consumer, "standalone, managed and workflow examples", ())
        source = consumer / "test/workflow_consumer_test.gleam"
        valid = source.read_text()
        for name, before, after, markers in CASES:
            if valid.count(before) != 1:
                raise SystemExit(f"Expected one example of {name}")
            source.write_text(valid.replace(before, after))
            check(consumer, name, markers)
        source.write_text(valid)
        check(consumer, "restored workflow examples", ())
        check_graph(consumer)


if __name__ == "__main__":
    main()
