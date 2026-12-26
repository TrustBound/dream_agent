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


def expect_type_error(root, problem, expression, markers, imports=""):
    source = root / "src/invalid_command.gleam"
    source.write_text(
        "import dream_agent/agent.{agent, type Agent, create_binding, input, model, format_input, add_tool}\n"
        "import dream_agent/execution.{StartCommand}\n"
        "import dream_access.{type Approval, Principal, create_agent_ref}\n"
        "import dream_uuid.{nil}\n"
        f"{imports}\n"
        "pub fn invalid() {\n"
        '  let definition: Agent(Nil, String, String) = agent(name: "helper")\n'
        "  let helper = create_binding(definition, reference: create_agent_ref(nil))\n"
        f"  {expression}\n"
        "}\n"
    )
    result = subprocess.run(["gleam", "check"], cwd=root, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if not result.returncode or not all(marker in result.stdout for marker in markers):
        raise SystemExit(f"Unexpected result for {problem}\n{result.stdout}")
    source.unlink()
    print(f"Detected {problem}")


def check_revision_forms(copy):
    imports = ("import dream_agent/workflow.{create_revision_stage}\n"
               "import dream_agent/config.{type Branch}")
    expect_type_error(copy, "a reviewer that cannot read the draft",
                      'fn(writer: Branch(Nil, Int, String), reviewer: Branch(Nil, Bool, Int)) { '
                      'create_revision_stage(writer, reviewer:, accepted: fn(_) { True }, rounds: 2) }',
                      ["Type mismatch", "String", "Bool"], imports)
    expect_type_error(copy, "a writer that cannot accept the verdict",
                      'fn(writer: Branch(Nil, Int, String), reviewer: Branch(Nil, String, Bool)) { '
                      'create_revision_stage(writer, reviewer:, accepted: fn(_) { True }, rounds: 2) }',
                      ["Type mismatch", "Int", "Bool"], imports)
    expect_type_error(copy, "a stage with no review count",
                      'fn(writer: Branch(Nil, Int, String), reviewer: Branch(Nil, String, Int)) { '
                      'create_revision_stage(writer, reviewer:, accepted: fn(_) { True }) }',
                      ["Incorrect arity", "rounds"], imports)


def check_vote_forms(copy):
    imports = ("import dream_agent/workflow.{type Voter, Voters, add_vote_stage}\n"
               "pub type Decision { Pass Hold }")
    expect_type_error(copy, "a voting stage without a first member",
                      'Voters(others: [])',
                      ["Incorrect arity", "first"], imports)
    expect_type_error(copy, "a text veto where a typed decision is required",
                      'fn(voter: Voter(Nil, String, Decision, String)) { '
                      'add_vote_stage(definition, Voters(voter, []), veto: ["hold"], tie: Hold) }',
                      ["Type mismatch", "Decision", "String"], imports)
    expect_type_error(copy, "a panel with incompatible choices",
                      'fn(one: Voter(Nil, String, Decision, String), '
                      'two: Voter(Nil, String, Int, String)) { Voters(one, [two]) }',
                      ["Type mismatch", "Decision", "Int"], imports)
    expect_type_error(copy, "a voting stage following an incompatible result",
                      'fn(voter: Voter(Nil, Int, Decision, String)) { '
                      'add_vote_stage(definition, Voters(voter, []), veto: [], tie: Hold) }',
                      ["Type mismatch", "Int", "String"], imports)


def check_map_forms(copy):
    imports = ("import dream_agent/workflow.{add_map_stage}\n"
               "import dream_agent/config.{type Definition}")
    expect_type_error(copy, "a map stage following a scalar",
                      'fn(codec: Definition(String, String)) { '
                      'add_map_stage(definition, helper, definition: codec) }',
                      ["Type mismatch", "List(", "String"], imports)
    expect_type_error(copy, "a worker with a different item type",
                      'fn(parent: Agent(Nil, String, List(Int)), codec: Definition(String, String)) { '
                      'add_map_stage(parent, helper, definition: codec) }',
                      ["Type mismatch", "Int", "String"], imports)
    expect_type_error(copy, "a mapped definition with a different output",
                      'fn(parent: Agent(Nil, String, List(String)), codec: Definition(String, Int)) { '
                      'add_map_stage(parent, helper, definition: codec) }',
                      ["Type mismatch", "Int", "String"], imports)


def check_parallel_forms(copy):
    imports = ("import dream_agent/workflow.{AllRequired, add_parallel_stage}\n"
               "import dream_agent/config.{type Definition}")
    expect_type_error(copy, "a parallel check whose input differs from the preceding output",
                      'fn(parent: Agent(Nil, String, Int), codec: Definition(String, String)) { '
                      'add_parallel_stage(parent, [#(helper, codec)], rule: AllRequired) }',
                      ["Type mismatch", "Int", "String"], imports)
    expect_type_error(copy, "a parallel group with incompatible result types",
                      'fn(other: agent.AgentBinding(Nil, String, Int), codec: Definition(String, String), '
                      'different: Definition(String, Int)) { add_parallel_stage(definition, '
                      '[#(helper, codec), #(other, different)], rule: AllRequired) }',
                      ["Type mismatch", "Int", "String"], imports)
    expect_type_error(copy, "a parallel check over another service type",
                      'fn(parent: Agent(Int, String, String), codec: Definition(String, String)) { '
                      'add_parallel_stage(parent, [#(helper, codec)], rule: AllRequired) }',
                      ["Type mismatch", "Int", "Nil"], imports)


def check_sponsorship(copy):
    expect_type_error(copy, "an independent identity without a sponsor loader",
                      "agent.set_self_authority(definition)",
                      ["Incorrect arity", "sponsors"])
    expect_type_error(copy, "using a role name as a sponsor",
                      'agent.set_self_authority(definition, sponsors: fn(_, _) { Ok(["admin"]) })',
                      ["Type mismatch", "Principal", "String"])


def check_schedule_forms(copy):
    imports = (
        "import dream_agent/config.{add_schedule, create_config}\n"
        "import dream_agent/schedule.{schedule, every, one_organization}\n"
        "import dream_agent/topic.{create_text_topic}\n"
        "import dream_agent/identity.{DefinitionVersion}"
    )
    start = 'schedule(name: "digest", to: create_text_topic(name: "due", version: DefinitionVersion("1")), '
    audience = ', for: one_organization("tenant"))'
    expect_type_error(copy, "registration without a time",
                      'add_schedule(create_config(), ' + start + 'message: fn(_) { "now" }' + audience + ')',
                      ["Type mismatch", "schedule.Cadence", "String, Nil)"], imports)
    expect_type_error(copy, "saving an override without a time",
                      'fn(writer: ScheduleWriter(Nil, Nil), editor) { save_schedule('
                      + start + 'message: fn(_) { "now" }' + audience + ', writer, by: editor) }',
                      ["Type mismatch", "schedule.Cadence", "String, Nil)"],
                      imports + "\nimport dream_agent/runtime.{type ScheduleWriter, save_schedule}")
    expect_type_error(copy, "a bare number as a schedule interval",
                      start + 'message: fn(_) { "now" }' + audience + ' |> every(1)',
                      ["Type mismatch", "Duration", "Int"], imports)
    expect_type_error(copy, "a schedule without organizations",
                      start + 'message: fn(_) { "now" })',
                      ["Incorrect arity", "for"], imports)
    expect_type_error(copy, "a mismatched scheduled message",
                      start + 'message: fn(_) { 1 }' + audience,
                      ["Type mismatch", "String", "Int"], imports)


def check_agent_capacity(copy):
    expect_type_error(copy, "a raw integer as the depth policy",
                      "limit.set_max_depth(limit.create_limits(), 0)",
                      ["Type mismatch", "TreeDepth", "Int"], "import dream_agent/limit")
    expect_type_error(copy, "an unchecked number of delegation levels",
                      "limit.MaxDepth(0)",
                      ["Type mismatch", "PositiveDepth", "Int"], "import dream_agent/limit")
    expect_type_error(copy, "raw capacity in a limits override",
                      "limit.set_max_concurrent_agents(limit.create_limits(), 0)",
                      ["Type mismatch", "AgentCapacity", "Int"], "import dream_agent/limit")
    expect_type_error(copy, "raw capacity in a resolved shape",
                      "limit.Shape(limit.RootOnly, 0, 50, limit.CountExecuting)",
                      ["Type mismatch", "AgentCapacity", "Int"], "import dream_agent/limit")


def main():
    package = tomllib.loads(Path("gleam.toml").read_text())["name"]
    with tempfile.TemporaryDirectory() as directory:
        copy = Path(directory) / package
        shutil.copytree(".", copy, symlinks=True, ignore=shutil.ignore_patterns(".git"))
        check_sponsorship(copy)
        check_schedule_forms(copy)
        check_revision_forms(copy)
        check_vote_forms(copy)
        check_map_forms(copy)
        check_parallel_forms(copy)
        check_agent_capacity(copy)
        guide = copy / "build/dev/docs" / package / "guides/index.html"
        rendered = guide.read_text()
        guide.write_text(rendered.replace("</body>", (
            '<a href="#missing-section">Missing section</a>'
            '<a href="missing-guide.html">Missing guide</a></body>'
        )))
        broken = subprocess.run(["python3", "scripts/check-guide-links.py"],
                                cwd=copy, text=True, capture_output=True)
        if broken.returncode != 1 or not all(
            target in broken.stderr for target in ("-> #missing-section", "-> missing-guide.html")
        ):
            raise SystemExit(f"Expected both broken links in the guide report\n{broken.stderr}")
        guide.write_text(rendered)
        print("Detected a missing guide page and a missing section")

        suite = copy / "test/dream_agent/money_test.gleam"
        original = suite.read_text()
        expected, wrong = 'be_equal(5_000_000)', 'be_equal(5_000_001)'
        if expected not in original:
            raise SystemExit(f"Fixture assertion missing from {suite}")
        suite.write_text(original.replace(expected, wrong, 1))
        subprocess.run(["gleam", "format", str(suite)], check=True, cwd=copy)
        expect_failure(copy, "a failing assertion", "1 failed")
        suite.write_text(original)

        readme = copy / "README.md"
        original = readme.read_text()
        readme.write_text(original.replace("// ->", "// stale ->", 1))
        expect_failure(copy, "a stale example", "README.md:")
        readme.write_text(original)

        expect_type_error(copy, "an unchecked binding submitted as a pending sign-in",
                          'fn(binding: Binding, callback: Callback) { validate_callback(binding, callback) }',
                          ["Type mismatch", "Pending", "Binding"],
                          "import dream_agent/oauth.{type Binding, type Callback, validate_callback}")
        expect_type_error(copy, "an unchecked turn substituted for a checked turn",
                          'get_checked_plan(create_state(definition, input: "test", reference: "turn"))',
                          ["Type mismatch", "CheckedTurn", "State"],
                          "import dream_agent/turn.{create_state, get_checked_plan}")
        expect_type_error(copy, "a number submitted to the active text speaker",
                          'execution.set_input(execution.create_session_request(session: SessionId(nil)), 42)',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/identity.{SessionId}")
        expect_type_error(copy, "a run version used as a decision version",
                          'Decision(DecisionId(nil), RunVersion(nil), "red", None, None, "view")',
                          ["Type mismatch", "DecisionVersion", "RunVersion"],
                          "import dream_agent/decision.{Decision}\n"
                          "import dream_agent/identity.{DecisionId, RunVersion}\n"
                          "import gleam/option.{None}")
        expect_type_error(copy, "an action revision used as a decision version",
                          'Decision(DecisionId(nil), ActionRevision(nil), "red", None, None, "view")',
                          ["Type mismatch", "DecisionVersion", "ActionRevision"],
                          "import dream_agent/decision.{Decision}\n"
                          "import dream_agent/identity.{DecisionId}\n"
                          "import dream_agent/action.{ActionRevision}\n"
                          "import gleam/option.{None}")
        expect_type_error(copy, "a completed execution used as a goal result",
                          'Assessment(Completed(TextOutput("done")), [], [])',
                          ["Type mismatch", "GoalResult", "Outcome"],
                          "import dream_agent/goal.{Assessment}\n"
                          "import dream_agent/outcome.{Completed, TextOutput}")
        expect_type_error(copy, "a goal used to identify a requirement",
                          'RequirementResult(GoalRef(nil), NotAssessed, [])',
                          ["Type mismatch", "GoalRef", "RequirementRef"],
                          "import dream_agent/goal.{GoalRef, NotAssessed, RequirementResult}")
        expect_type_error(copy, "a requirement used as supporting evidence",
                          'Assessment(Achieved, [], [RequirementRef(nil)])',
                          ["Type mismatch", "RequirementRef", "EvidenceRef"],
                          "import dream_agent/goal.{Achieved, Assessment, RequirementRef}")
        expect_type_error(copy, "a token cap without its own accounting mode",
                          'TokenCap(kind: TotalTokens, tokens: 200_000)',
                          ["Incorrect arity", " - mode"],
                          "import dream_agent/limit.{TokenCap, TotalTokens}")
        expect_type_error(copy, "a settlement without an invalid usage policy",
                          'fn(book: Ledger, report: ModelReceipt, id: AttemptId) { '
                          'apply_receipt(book, report, attempt: id) }',
                          ["Incorrect arity", " - on_invalid"],
                          "import dream_agent/accounting.{type Ledger, apply_receipt}\n"
                          "import dream_agent/action.{type AttemptId}\n"
                          "import dream_agent/provider.{type ModelReceipt}")
        expect_type_error(copy, "a business action used as a dispatch",
                          'fn(book: Ledger, controls: ResolvedControls(dream_uuid.Uuid)) { '
                          'start_tool(book, ActionRef(nil), controls) }',
                          ["Type mismatch", "ActionRef", "AttemptId"],
                          "import dream_agent/accounting.{type Ledger, start_tool}\n"
                          "import dream_agent/action.{ActionRef}\n"
                          "import dream_agent/limit.{type ResolvedControls}")
        command_imports = (
            "import dream_agent/action.{ActionRef}\n"
            "import dream_agent/tool.{type Tool}"
        )
        expect_type_error(copy, "a draft submitted without a typed input",
                          'fn(commands: execution.RunStore(Nil, Nil, String, String)) { '
                          'execution.start_run(execution.create_request(agent: helper), commands, by: Principal("lee", "lab", [])) }',
                          ["Type mismatch", "RunRequest", "RequestDraft"], command_imports)
        expect_type_error(copy, "a run identifier substituted for a remote job",
                          'fn(scope: Scope) { RemoteJob(RunId(nil), scope, Nil) }',
                          ["Type mismatch", "RemoteJobId", "RunId"],
                          "import dream_agent/sandbox.{type Scope, RemoteJob}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "an action reference substituted for a remote attempt",
                          'fn(job: RemoteJob(Nil)) { RemoteReply(job, ActionRef(nil), Nil) }',
                          ["Type mismatch", "ActionRef", "AttemptId"],
                          "import dream_agent/sandbox.{type RemoteJob, RemoteReply}\n"
                          "import dream_agent/action.{ActionRef}")
        expect_type_error(copy, "a sandbox operation for the wrong backend",
                          'fn(session: Session(String, Int), work: Request(Int)) { run_operation(session, work) }',
                          ["Type mismatch", "Request", "String", "Int"],
                          "import dream_agent/sandbox.{type Session, type Request, run_operation}")
        expect_type_error(copy, "a session ID substituted for a sandbox run ID",
                          'Scope("red", SessionId(nil))',
                          ["Type mismatch", "RunId", "SessionId"],
                          "import dream_agent/sandbox.{Scope}\nimport dream_agent/identity.{SessionId}")
        expect_type_error(copy, "a stdio server without a sandbox",
                          'stdio_server(name: "files", command: "mcp-files", arguments: [])',
                          ["Incorrect arity", " - inside"], "import dream_agent/mcp.{stdio_server}")
        expect_type_error(copy, "a sandbox without the stdio operation protocol",
                          'fn(inside: Sandbox(Nil, Nil, String, Nil)) { '
                          'stdio_server(name: "files", command: "mcp-files", arguments: [], inside:) }',
                          ["Type mismatch", "StdioOperation", "String"],
                          "import dream_agent/mcp.{stdio_server}\nimport dream_agent/sandbox.{type Sandbox}")
        expect_type_error(copy, "a client session used to stop a sandboxed child",
                          'fn(session: Session) { stop_stdio(session) }',
                          ["Type mismatch", "Stdio", "Session"],
                          "import dream_agent/mcp.{type Session, stop_stdio}")
        expect_type_error(copy, "a forged outgoing MCP request",
                          'fn(session: mcp.Session) { mcp.Outbound(session, IntegerId(7), "{}") }',
                          ["Outbound", "Use of private value"],
                          "import dream_agent/mcp\nimport dream_agent/identity.{IntegerId}")
        expect_type_error(copy, "a client session substituted for an outgoing request",
                          'fn(session: mcp.Session, http: mcp.HttpTransport(Nil)) { mcp.run_post(session, http) }',
                          ["Type mismatch", "Outbound", "Session"], "import dream_agent/mcp")
        expect_type_error(copy, "a caller session used to inject an MCP response",
                          'fn(session: Session) { handle_packet(session, "{}") }',
                          ["Type mismatch", "Transport", "Session"],
                          "import dream_agent/mcp.{type Session, handle_packet}")
        expect_type_error(copy, "a caller session used to close the MCP connection",
                          'fn(session: Session) { stop_session(session) }',
                          ["Type mismatch", "Transport", "Session"],
                          "import dream_agent/mcp.{type Session, stop_session}")
        expect_type_error(copy, "a run ID used as an MCP request ID",
                          'Call(RunId(nil), "ping", None)',
                          ["Type mismatch", "RpcId", "RunId"],
                          "import dream_agent/mcp.{Call}\nimport dream_agent/identity.{RunId}\n"
                          "import gleam/option.{None}")
        expect_type_error(copy, "a session ID submitted as a helper address",
                          'HelperId(SessionId(nil))',
                          ["Type mismatch", "SessionId", "RunId"],
                          "import dream_agent/subagent.{HelperId}\n"
                          "import dream_agent/identity.{SessionId}")
        expect_type_error(copy, "a message addressed with an unbound display name",
                          'fn(pin: Pin) { HelperAddress("helper", "name", SessionId(nil), pin) }',
                          ["Type mismatch", "RunId", "String"],
                          "import dream_agent/subagent.{HelperAddress}\n"
                          "import dream_agent/identity.{SessionId}\nimport dream_agent/config.{type Pin}")
        expect_type_error(copy, "a root request submitted for model sampling",
                          'fn(request: RootRequest, policy: Sampling(Nil, Nil)) { run_sampling(request, policy) }',
                          ["Type mismatch", "RootRequest", "SamplingRequest"],
                          "import dream_agent/mcp.{type RootRequest, type Sampling, run_sampling}")
        expect_type_error(copy, "a model request submitted for sandbox roots",
                          'fn(request: SamplingRequest, space: Session(Nil, List(String)), op: Request(Nil)) { run_roots(request, space, op) }',
                          ["Type mismatch", "RootRequest", "SamplingRequest"],
                          "import dream_agent/mcp.{type SamplingRequest, run_roots}\n"
                          "import dream_agent/sandbox.{type Session, type Request}")
        expect_type_error(copy, "a session substituted for a modern tool revision",
                          'fn(session: Session) { start_tool_list(session, TextId("next"), new()) }',
                          ["Type mismatch", "ToolRevision", "Session"],
                          "import dream_agent/mcp.{type Session, start_tool_list}\n"
                          "import dream_agent/identity.{TextId}\nimport gleam/dict.{new}")
        expect_type_error(copy, "an unvalidated wire call used as a checked tool",
                          'fn(revision: ToolRevision, call: Call) { start_tool_call(revision, call) }',
                          ["Type mismatch", "ToolCall", "Call"],
                          "import dream_agent/mcp.{type ToolRevision, type Call, start_tool_call}")
        expect_type_error(copy, "a wire ID substituted for an elicitation handle",
                          'save_legacy_answer(TextId("request"), Decline)',
                          ["Type mismatch", "Elicitation", "RpcId"],
                          "import dream_agent/mcp.{Decline, save_legacy_answer}\n"
                          "import dream_agent/identity.{TextId}")
        expect_type_error(copy, "a model reply substituted for a reviewed MCP decision",
                          'fn(request: Elicitation) { save_legacy_answer(request, "yes") }',
                          ["Type mismatch", "LegacyAnswer", "String"],
                          "import dream_agent/mcp.{type Elicitation, save_legacy_answer}")
        expect_type_error(copy, "a transport substituted for a legacy client session",
                          'fn(transport: Transport, probe: Discovery) { start_initialization(transport, probe) }',
                          ["Type mismatch", "Session", "Transport"],
                          "import dream_agent/mcp.{type Discovery, type Transport, start_initialization}")
        expect_type_error(copy, "a raw call substituted for MCP discovery",
                          'fn(session: Session, raw: Call) { start_discovery(session, raw) }',
                          ["Type mismatch", "Discovery", "Call"],
                          "import dream_agent/mcp.{type Call, type Session, start_discovery}")
        expect_type_error(copy, "a run ID substituted for an MCP discovery ID",
                          'Discovery(RunId(nil), "v", "client", "release", new())',
                          ["Type mismatch", "RpcId", "RunId"],
                          "import dream_agent/mcp.{Discovery}\nimport dream_agent/identity.{RunId}\n"
                          "import gleam/dict.{new}")
        expect_type_error(copy, "an outbound message substituted for the discovery session",
                          'fn(outbound: Outbound) { load_protocol(outbound) }',
                          ["Type mismatch", "Session", "Outbound"],
                          "import dream_agent/mcp.{type Outbound, load_protocol}")
        expect_type_error(copy, "a tree ledger substituted for organization accounting",
                          'get_organization_balances(create_ledger(RunId(nil)), nil)',
                          ["Type mismatch", "Ledger", "OrganizationLedger"],
                          "import dream_agent/accounting.{create_ledger, get_organization_balances}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "unchecked controls used for organization dispatch",
                          'fn(account: OrganizationLedger, controls: ResolvedControls(dream_uuid.Uuid)) { '
                          'start_organization_tool(account, AttemptId(nil), controls) }',
                          ["Type mismatch", "ResolvedControls", "OrganizationControls"],
                          "import dream_agent/accounting.{type OrganizationLedger, start_organization_tool}\n"
                          "import dream_agent/action.{AttemptId}\n"
                          "import dream_agent/limit.{type ResolvedControls}")
        expect_type_error(copy, "a run identifier substituted for an organization attempt",
                          'fn(account: OrganizationLedger) { get_organization_record(account, RunId(nil)) }',
                          ["Type mismatch", "AttemptId", "RunId"],
                          "import dream_agent/accounting.{type OrganizationLedger, get_organization_record}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "a run substituted for drain authority",
                          'DrainReceipt(nil, RunId(nil))', ["Type mismatch", "RunId", "DrainAuthority"],
                          "import dream_agent/runtime.{DrainReceipt}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "a drain store for another runtime service",
                          'fn(runtime: Runtime(Nil), store: DrainStore(Int, Nil), operator: dream_access.Principal) { '
                          'start_drain(runtime, store, by: operator) }',
                          ["Type mismatch", "DrainStore", "Nil", "Int"],
                          "import dream_agent/runtime.{type Runtime, type DrainStore, start_drain}")
        expect_type_error(copy, "operator access without an intake operation",
                          'fn(runtime: Runtime(Nil), access: LiveAccess(Nil), operator: dream_access.Principal) { '
                          'start_drain(runtime, access, by: operator) }',
                          ["Type mismatch", "DrainStore", "LiveAccess"],
                          "import dream_agent/runtime.{type Runtime, type LiveAccess, start_drain}")
        expect_type_error(copy, "a local run substituted for a remote task",
                          'Poll(RunId(nil))', ["Type mismatch", "RunId", "TaskKey"],
                          "import dream_agent/a2a.{Poll}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "a task identifier substituted for an exchange ID",
                          'fn(peer: Endpoint) { Request(peer, #("A2A-Version", "1.0"), '
                          'RemoteTaskId("work"), "") }', ["Type mismatch", "RpcId", "RemoteTaskId"],
                          "import dream_agent/a2a.{type Endpoint, Request}\n"
                          "import dream_agent/identity.{RemoteTaskId}")
        expect_type_error(copy, "a plan approval returned by a remote question callback",
                          'fn(peer: Client(Nil), approval: Approval) { '
                          'Client(..peer, question: fn(_, _) { Ok(AwaitingPlanApproval("plan", approval)) }) }',
                          ["Type mismatch", "ToolOutput", "QuestionRequest"],
                          "import dream_agent/a2a.{type Client, Client}\n"
                          "import dream_agent/tool.{AwaitingPlanApproval}")
        expect_type_error(copy, "a run substituted for an idle report session",
                          'IdleReport(RunId(nil), 1)', ["Type mismatch", "RunId", "SessionId"],
                          "import dream_agent/team.{IdleReport}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "a task body substituted for team mail",
                          'fn(letter: Letter) { Letter(..letter, body: TaskBody(nil)) }',
                          ["Type mismatch", "TaskBody", "MailBody"],
                          "import dream_agent/team.{type Letter, Letter, TaskBody}")
        expect_type_error(copy, "an envelope substituted for a committed delivery",
                          'fn(mail: Envelope, store: MailStore) { load_notice(mail, store) }',
                          ["Type mismatch", "Envelope", "MailDelivery"],
                          "import dream_agent/team.{type Envelope, type MailStore, load_notice}")
        expect_type_error(copy, "a display name used as a team member",
                          'team(name: "desk", lead: definition) |> add_member("worker")',
                          ["Type mismatch", "Agent", "String"],
                          "import dream_agent/team.{team, add_member}")
        expect_type_error(copy, "a team member requiring incompatible services",
                          'fn(other: Agent(Int, String, String)) { '
                          'team(name: "desk", lead: definition) |> add_member(other) }',
                          ["Type mismatch", "Int", "Nil"],
                          "import dream_agent/team.{team, add_member}")
        expect_type_error(copy, "a team registered under incompatible services",
                          'fn(other: Config(Int)) { add_team(other, team(name: "desk", lead: definition)) }',
                          ["Type mismatch", "Int", "Nil"],
                          "import dream_agent/team.{team}\n"
                          "import dream_agent/config.{type Config, add_team}")
        expect_type_error(copy, "a run substituted for the task being claimed",
                          'ClaimTask(RunId(nil))', ["Type mismatch", "RunId", "TaskId"],
                          "import dream_agent/team.{ClaimTask}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "a task substituted for its team",
                          'fn(store: TaskStore) { load_tasks(TaskId(nil), store) }',
                          ["Type mismatch", "TaskId", "TeamId"],
                          "import dream_agent/team.{type TaskStore, TaskId, load_tasks}")
        expect_type_error(copy, "a team substituted for a task body",
                          'CreateTask(TaskId(nil), TeamId(nil), [])',
                          ["Type mismatch", "TaskBody", "TeamId"],
                          "import dream_agent/team.{CreateTask, TaskId, TeamId}")
        expect_type_error(copy, "a random observation substituted for workflow time",
                          'let observed: Step(Timestamp) = random_step(key: "observed")\n  observed',
                          ["Type mismatch", "Timestamp", "BitArray"],
                          "import dream_agent/workflow.{type Step, random_step}\n"
                          "import gleam/time/timestamp.{type Timestamp}")
        expect_type_error(copy, "a delay substituted for a workflow question",
                          'fn(delay: Duration) { let value: Step(Answer) = wait_step(key: "owner", for: delay) value }',
                          ["Type mismatch", "Answer", "Nil"],
                          "import dream_agent/workflow.{type Step, wait_step}\n"
                          "import dream_agent/question.{type Answer}\n"
                          "import gleam/time/duration.{type Duration}")
        expect_type_error(copy, "a run substituted for the tool of a workflow action",
                          'fn(effect: Effect) { ToolAction(RunId(nil), effect, json.null(), None) }',
                          ["Type mismatch", "ToolRef", "RunId"],
                          "import dream_agent/workflow.{ToolAction}\n"
                          "import dream_agent/identity.{RunId}\n"
                          "import dream_agent/replay.{type Effect}\n"
                          "import gleam/json\nimport gleam/option.{None}")
        expect_type_error(copy, "a binding substituted for an agent diagram definition",
                          'agent.agent_to_mermaid(helper)',
                          ["Type mismatch", "AgentBinding", "Agent"])
        expect_type_error(copy, "an action reference substituted for a fork input source",
                          'fn(stored: StoredInput) { ForkInput(ActionRef(nil), stored) }',
                          ["Type mismatch", "InputSource", "ActionRef"],
                          "import dream_agent/recovery.{ForkInput}\n"
                          "import dream_agent/config.{type StoredInput}\n"
                          "import dream_agent/action.{ActionRef}")
        expect_type_error(copy, "a run substituted for a fork source session",
                          'ForkLink(3, RunId(nil), RunId(nil), 1, '
                          'AgentDefinition(create_agent_ref(nil), DefinitionVersion("v1")), '
                          'execution.FinishedStep(UserMessageStep))',
                          ["Type mismatch", "SessionId", "RunId"],
                          "import dream_agent/recovery.{ForkLink}\n"
                          "import dream_agent/replay.{AgentDefinition}\n"
                          "import dream_agent/identity.{RunId, DefinitionVersion}\n"
                          "import dream_agent/outcome.{UserMessageStep}")
        expect_type_error(copy, "a missing target in a typed route",
                          'fn(router: agent.AgentBinding(Nil, String, Desk), codec: Definition(String, Desk), '
                          'target: Definition(String, String)) { add_route(definition, using: router, '
                          'definition: codec, to: fn(desk) { case desk { Billing -> Branch(helper, target) } }) }',
                          ["Inexhaustive", "Returns"],
                          "import dream_agent/config.{type Definition, Branch, add_route}\n"
                          "type Desk { Billing Returns }")
        expect_type_error(copy, "a destination that accepts the choice instead of the original input",
                          'fn(router: agent.AgentBinding(Nil, String, Int), codec: Definition(String, Int), '
                          'other: agent.AgentBinding(Nil, Int, String), target: Definition(Int, String)) { '
                          'add_route(definition, using: router, definition: codec, to: fn(_) { Branch(other, target) }) }',
                          ["Type mismatch", "Int", "String"],
                          "import dream_agent/config.{type Definition, Branch, add_route}")
        expect_type_error(copy, "a child stage incompatible with the prior output",
                          'fn(parent: Agent(Nil, String, Int), codec: Definition(String, String)) { '
                          'add_stage(parent, helper, definition: codec) }',
                          ["Type mismatch", "Int", "String"],
                          "import dream_agent/config.{type Definition, add_stage}")
        expect_type_error(copy, "a stage with a differently typed result codec",
                          'fn(codec: Definition(String, Int)) { add_stage(definition, helper, definition: codec) }',
                          ["Type mismatch", "Int", "String"],
                          "import dream_agent/config.{type Definition, add_stage}")
        expect_type_error(copy, "a stage with incompatible application services",
                          'fn(parent: Agent(Int, String, String), codec: Definition(String, String)) { '
                          'add_stage(parent, helper, definition: codec) }',
                          ["Type mismatch", "Int", "Nil"],
                          "import dream_agent/config.{type Definition, add_stage}")
        expect_type_error(copy, "an unbound agent used for workflow execution",
                          'fn(flow: Workflow(Nil), codecs: Definition(String, String)) { '
                          'run_agent_step(flow, key: "review", agent: definition, definition: codecs, input: "draft") }',
                          ["Type mismatch", "AgentBinding", "Agent"],
                          "import dream_agent/workflow.{type Workflow, run_agent_step}\n"
                          "import dream_agent/config.{type Definition}")
        expect_type_error(copy, "a revision verdict incompatible with the writer",
                          'fn(flow: Workflow(Nil), codecs: Definition(String, String), review: ReviewRecord(String, Int)) { '
                          'run_revision_step(flow, key: "writer", writer: helper, definition: codecs, review: review) }',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/workflow.{type Workflow, type ReviewRecord, run_revision_step}\n"
                          "import dream_agent/config.{type Definition}")
        expect_type_error(copy, "incompatible inputs for a parallel workflow",
                          'fn(flow: Workflow(Nil), codecs: Definition(String, String)) { '
                          'run_parallel_steps(flow, key: "research", agent: helper, definition: codecs, inputs: [4]) }',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/workflow.{type Workflow, run_parallel_steps}\n"
                          "import dream_agent/config.{type Definition}")
        expect_type_error(copy, "a run identifier used to delete a saved rule",
                          'fn(source: OrganizationRules(Nil)) { '
                          'delete_rule(RunId(nil), source, by: Principal("lee", "lab", [])) }',
                          ["Type mismatch", "RuleId", "RunId"],
                          "import dream_agent/rule.{type OrganizationRules, delete_rule}\n"
                          "import dream_agent/identity.{RunId}")
        expect_type_error(copy, "an organization string used as a rule editor",
                          'fn(rule: Rule, source: OrganizationRules(Nil)) { '
                          'save_rule(rule, source, by: "lab") }',
                          ["Type mismatch", "Principal", "String"],
                          "import dream_agent/rule.{type OrganizationRules, type Rule, save_rule}")
        expect_type_error(copy, "a raw draft substituted for worker activity",
                          'fn(run: execution.Run, runtime: Runtime(Nil)) { '
                          'run_with_activity(run, runtime, path: "lead", doing: "draft", during: fn() { Nil }) }',
                          ["Type mismatch", "Activity", "String"],
                          "import dream_agent/runtime.{type Runtime, run_with_activity}")
        expect_type_error(copy, "an organization name substituted for an operator",
                          'fn(runtime: Runtime(Nil), access: LiveAccess(Nil)) { '
                          'get_live_runs(runtime, access, by: "team") }',
                          ["Type mismatch", "Principal", "String"],
                          "import dream_agent/runtime.{type LiveAccess, type Runtime, get_live_runs}")
        expect_type_error(copy, "an untyped guardrail verdict",
                          'input_guardrail(name: "check", check: fn(_) { True })',
                          ["Type mismatch", "Verdict", "Bool"],
                          "import dream_agent/guardrail.{input_guardrail}")
        expect_type_error(copy, "a draft event used as a final display value",
                          'create_checked_text(definition, DraftDelta("fragment"))',
                          ["Type mismatch", "Diagnostic", "String"],
                          "import dream_agent/event.{DraftDelta, create_checked_text}")
        expect_type_error(copy, "a content-bearing run passed to live selection",
                          'fn(run: execution.Run, plan: LiveEvaluation(Nil, Bool, Nil)) { run_sampled_evaluation(run, plan) }',
                          ["Type mismatch", "LiveSource", "Run"],
                          "import dream_agent/evaluation.{type LiveEvaluation, run_sampled_evaluation}")
        expect_type_error(copy, "a session substituted for a live source version",
                          'fn(pin: Pin) { LiveSource("lab", RunId(nil), SessionId(nil), pin) }',
                          ["Type mismatch", "SessionId", "RunVersion"],
                          "import dream_agent/evaluation.{LiveSource}\n"
                          "import dream_agent/config.{type Pin}\n"
                          "import dream_agent/identity.{RunId, SessionId}")
        expect_type_error(copy, "a raw draft used as checked span content",
                          'fn(scope: Trace(Nil)) { run_span(scope, AgentRun("test"), content: Some("private"), work: fn(_) { Ok(Nil) }) }',
                          ["Type mismatch", "ReleasedText", "String"],
                          "import dream_agent/trace.{type Trace, AgentRun, run_span}\n"
                          "import gleam/option.{Some}")
        expect_type_error(copy, "a diagnostic used as checked span content",
                          'fn(scope: Trace(Nil)) { run_span(scope, AgentRun("test"), content: Some(DraftDelta("private")), work: fn(_) { Ok(Nil) }) }',
                          ["Type mismatch", "ReleasedText", "Diagnostic"],
                          "import dream_agent/trace.{type Trace, AgentRun, run_span}\n"
                          "import dream_agent/event.{DraftDelta}\nimport gleam/option.{Some}")
        expect_type_error(copy, "a receipt fabricated by a response hook",
                          'fn(reply: ModelResponse, saved: ModelReceipt) { run_after_model(reply, fn(_, _) { saved }, services: Nil) }',
                          ["Type mismatch", "AfterModel", "ModelReceipt"],
                          "import dream_agent/hook.{run_after_model}\n"
                          "import dream_agent/provider.{type ModelResponse, type ModelReceipt}")
        expect_type_error(copy, "an approval returned instead of a tool check",
                          'fn(request: ToolRequest, approval: Approval) { run_before_tool(request, fn(_, _) { approval }, services: Nil) }',
                          ["Type mismatch", "BeforeTool", "Approval"],
                          "import dream_agent/hook.{type ToolRequest, run_before_tool}")
        expect_type_error(copy, "a model name substituted for a judge model",
                          'judge(name: "clarity", model: "model", rubric: "Explain why")',
                          ["Type mismatch", "Model", "String"],
                          "import dream_agent/evaluation.{judge}")
        expect_type_error(copy, "a judge score without a reason",
                          'Scored(False)',
                          ["Type mismatch", "Score", "Bool"],
                          "import dream_agent/evaluation.{Scored}")
        expect_type_error(copy, "recipient names substituted for principals",
                          'execution.create_request(agent: helper) |> execution.set_input("hello") '
                          '|> execution.set_readers(["lee"])',
                          ["Type mismatch", "Principal", "String"])
        expect_type_error(copy, "readers on an unfinished request",
                          'execution.create_request(agent: helper) '
                          '|> execution.set_readers([Principal("lee", "team", [])])',
                          ["Type mismatch", "RunRequest", "RequestDraft"])
        expect_type_error(copy, "a display name used as a handoff destination",
                          'agent.add_handoff(definition, to: "worker", description: "Invoices")',
                          ["Type mismatch", "Agent", "String"])
        expect_type_error(copy, "a handoff target with incompatible services",
                          'fn(other: Agent(Int, String, String)) { agent.add_handoff(definition, '
                          'to: other, description: "Invoices") }',
                          ["Type mismatch", "Agent", "Nil", "Int"])
        expect_type_error(copy, "a fresh value that replaces a recorded input",
                          'execution.create_continuation(SessionId(nil), agent: helper) '
                          '|> execution.set_input("replacement")',
                          ["Type mismatch", "RunRequest", "RequestDraft"],
                          "import dream_agent/identity.{SessionId}")
        expect_type_error(copy, "a continuation submitted to an incompatible store",
                          'fn(commands: execution.RunStore(Nil, Nil, Int, String)) { '
                          'execution.create_continuation(SessionId(nil), agent: helper) '
                          '|> execution.start_run(commands, by: Principal("lee", "lab", [])) }',
                          ["Type mismatch", "RunStore", "Int", "String"],
                          "import dream_agent/identity.{SessionId}")
        expect_type_error(copy, "a number supplied to a text request",
                          'execution.create_request(agent: helper) |> execution.set_input(42)',
                          ["Type mismatch", "String", "Int"], command_imports)
        expect_type_error(copy, "attachments substituted for the required input",
                          'execution.create_request(agent: helper) |> execution.add_parts([UserText("text")])',
                          ["Type mismatch", "RunRequest", "RequestDraft"],
                          "import dream_agent/message.{UserText}")
        reader_imports = "import dream_agent/config.{type Registry, type Definition}"
        expect_type_error(copy, "a result reader for a different output type",
                          'fn(run: execution.Run, registry: Registry(Nil), definition: Definition(String, Int)) { '
                          'execution.get_output(run, registry, of: helper, definition:) }',
                          ["Type mismatch", "Definition(String, String)", "Definition(String, Int)"],
                          reader_imports)
        expect_type_error(copy, "a result reader with an incompatible input contract",
                          'fn(run: execution.Run, registry: Registry(Nil), definition: Definition(Int, String)) { '
                          'execution.get_output(run, registry, of: helper, definition:) }',
                          ["Type mismatch", "Definition(String, String)", "Definition(Int, String)"],
                          reader_imports)
        expect_type_error(copy, "a result reader for another service registry",
                          'fn(run: execution.Run, registry: Registry(Int), definition: Definition(String, String)) { '
                          'execution.get_output(run, registry, of: helper, definition:) }',
                          ["Type mismatch", "AgentBinding(Int, String, String)", "AgentBinding(Nil, String, String)"],
                          reader_imports)
        tree_imports = "import dream_agent/config.{type Definition, type Registration, type Config}"
        expect_type_error(copy, "a child using different services from its parent",
                          'fn(parent: Registration(Nil), child: Registration(Int)) { '
                          'config.add_child(parent, child) }',
                          ["Type mismatch", "Registration(Nil)", "Registration(Int)"], tree_imports)
        expect_type_error(copy, "a registration using different services from its configuration",
                          'fn(scope: Config(Int), tree: Registration(Nil)) { '
                          'config.add_registration(scope, tree) }',
                          ["Type mismatch", "Registration(Int)", "Registration(Nil)"], tree_imports)
        expect_type_error(copy, "an integer definition for a text child",
                          'fn(numbers: Definition(Int, Int)) { '
                          'config.create_registration(helper, definition: numbers) }',
                          ["Type mismatch", "Definition(String, String)", "Definition(Int, Int)"], tree_imports)
        topic_imports = "import dream_agent/topic.{type Topic, type Message, type PayloadCodec, MessageId}"
        expect_type_error(copy, "a completion subscription using a standalone definition",
                          'agent.get_completion_topic(definition)',
                          ["Type mismatch", "AgentBinding", "Agent(Nil, String, String)"],
                          topic_imports)
        expect_type_error(copy, "a completion subscription with another output type",
                          'let wrong: Topic(Int) = agent.get_completion_topic(helper)\n  wrong',
                          ["Type mismatch", "Topic(Int)", "Topic(String)"], topic_imports)
        expect_type_error(copy, "a number supplied to a text channel",
                          'fn(channel: Topic(String)) { topic.build_message(channel, 42, id: MessageId(nil)) }',
                          ["Type mismatch", "String", "Int"], topic_imports)
        expect_type_error(copy, "a foreign message key reader",
                          'fn(channel: Topic(String), key: fn(Int) -> String) { topic.set_message_key(channel, key) }',
                          ["Type mismatch", "fn(String) -> String", "fn(Int) -> String"], topic_imports)
        expect_type_error(copy, "a publication encoded with another payload type",
                          'fn(message: Message(String), codec: PayloadCodec(Int)) { '
                          'topic.serialize_publication(message, using: codec) }',
                          ["Type mismatch", "PayloadCodec(Int)", "PayloadCodec(String)"], topic_imports)
        evaluation_imports = "import dream_agent/evaluation.{type Dataset, type Expectation}"
        expect_type_error(copy, "a numeric input added to a text dataset",
                          'fn(cases: Dataset(String), check: Expectation) { '
                          'evaluation.add_case(cases, name: "wrong", input: 7, expect: check) }',
                          ["Type mismatch", "String", "Int"], evaluation_imports)
        expect_type_error(copy, "a goal in the execution expectation",
                          'evaluation.Expectation(Achieved, Achieved, None)',
                          ["Type mismatch", "ExecutionSummary", "GoalResult"],
                          evaluation_imports + "\nimport dream_agent/goal.{Achieved}\nimport gleam/option.{None}")
        expect_type_error(copy, "a raw execution in place of an attributed observation",
                          'fn(cases: Dataset(String), run: execution.Run) { '
                          'evaluation.run_evaluation(cases, fn(_) { Ok(run) }) }',
                          ["Type mismatch", "Observation", "Run"], evaluation_imports)
        operation_imports = "import dream_agent/access.{CallTool, PublishProcedure, ProcedureRef, ApproveAction}"
        expect_type_error(copy, "a display name used as tool authority",
                          'CallTool("refund")', ["Type mismatch", "ToolRef", "String"], operation_imports)
        expect_type_error(copy, "an agent identity used as a tool identity",
                          'CallTool(create_agent_ref(nil))', ["Type mismatch", "ToolRef", "AgentRef"],
                          operation_imports)
        expect_type_error(copy, "a model review manufactured outside the mode check",
                          'fn(model: Model, decision: authorization.ToolDecision) { '
                          'authorization.ModelReview(model, decision) }',
                          ["ModelReview", "Use of private value"],
                          "import dream_agent/authorization\nimport dream_agent/provider.{type Model}")
        expect_type_error(copy, "a raw identifier used to construct the opaque tool reference",
                          'CallTool(access.ToolRef(nil))', ["ToolRef", "Use of private value"], operation_imports)
        expect_type_error(copy, "an agent version used to publish a procedure",
                          'PublishProcedure(ProcedureRef(nil), DefinitionVersion("one"))',
                          ["Type mismatch", "ProcedureVersion", "DefinitionVersion"],
                          operation_imports + "\nimport dream_agent/identity.{DefinitionVersion}")
        expect_type_error(copy, "an attempt substituted for an action revision",
                          'ApproveAction(ActionRef(nil), AttemptId(nil))',
                          ["Type mismatch", "ActionRevision", "AttemptId"],
                          operation_imports + "\nimport dream_agent/action.{ActionRef, AttemptId}")
        expect_type_error(copy, "a configurable wait used as an interactive driver",
                          'fn(use_driver: fn(fn(execution.RunRequest(Nil, String, String), '
                          'execution.RunStore(Nil, Nil, String, String), dream_access.Principal) -> '
                          'Result(execution.Run, Error(AgentError))) -> Nil) { '
                          'use_driver(execution.run_agent_until) }',
                          ["Type mismatch", "ReturnWhen", "Principal"],
                          "import dream_agent/error.{type AgentError}\nimport dream_errors.{type Error}")
        hook_imports = "import dream_agent/hook.{type BeforeTool, RewriteCall}\nimport gleam/json"
        expect_type_error(copy, "a hook attempting to assign a revision",
                          'RewriteCall(json.string("changed"), ActionRevision(nil))',
                          ["Incorrect arity", "RewriteCall"],
                          hook_imports + "\nimport dream_agent/action.{ActionRevision}")
        expect_type_error(copy, "a permission verdict used to grant access from a hook",
                          'fn() -> BeforeTool { dream_access.Allow }',
                          ["Type mismatch", "Verdict", "BeforeTool"], hook_imports)
        expect_type_error(copy, "a hook trying to substitute a tool for arguments",
                          'RewriteCall(create_tool_ref(nil))',
                          ["Type mismatch", "ToolRef", "Json"],
                          hook_imports + "\nimport dream_agent/access.{create_tool_ref}")
        helper_imports = "import dream_agent/subagent\nimport dream_agent/identity.{RunId}"
        expect_type_error(copy, "a run used as a report trigger",
                          'fn(parent, store) { subagent.apply_report(parent, store, '
                          'trigger: RunId(nil)) }',
                          ["Type mismatch", "ReportTrigger", "RunId"], helper_imports)
        expect_type_error(copy, "a park without a pending child",
                          'subagent.Parked(identity.RunVersion(nil), [], [])',
                          ["Type mismatch", "RunId", "List"], helper_imports)
        expect_type_error(copy, "a report trigger used as a parent version",
                          'subagent.ReportReceipt(RunId(nil), 2, subagent.ReportTrigger(nil))',
                          ["Type mismatch", "RunVersion", "ReportTrigger"], helper_imports)
        proof_imports = "import dream_agent/accounting.{TokenBounds, build_bounds}\nimport gleam/option.{None, Some}"
        expect_type_error(copy, "token ceilings without an explicit cache read bound",
                          'TokenBounds(input: Some(1), output: Some(2), cache_write: None)',
                          ["Incorrect arity", "cache_read"], proof_imports)
        expect_type_error(copy, "a token count supplied as a monetary fee",
                          'build_bounds(tokens: fn(_) { TokenBounds(None,None,None,None) }, '
                          'charges: fn(_,_) { Some([1]) }, is_nondecreasing: fn(_) { False })',
                          ["Type mismatch", "Microdollars", "Int"], proof_imports)
        expect_type_error(copy, "a reservation proof without a conversion check",
                          'build_bounds(tokens: fn(_) { TokenBounds(None,None,None,None) }, '
                          'charges: fn(_,_) { None })',
                          ["Incorrect arity", "is_nondecreasing"], proof_imports)
        recovery_imports = "import dream_agent/recovery\nimport dream_agent/identity.{RunId}"
        expect_type_error(copy, "a raw integer used as a validated crash threshold",
                          'recovery.get_crash_threshold(1)',
                          ["Type mismatch", "CrashThreshold", "Int"], recovery_imports)
        expect_type_error(copy, "a recovery snapshot missing its threshold",
                          'fn(run) { recovery.Snapshot(run, RunId(nil), 0, steps: [], eligible: []) }',
                          ["Incorrect arity", "threshold"], recovery_imports)
        expect_type_error(copy, "a run ID used as a journal session",
                          'fn(binding, access, entry) { recovery.JournalStep("studio", RunId(nil), '
                          'RunId(nil), 1, binding, access, entry) }',
                          ["Type mismatch", "RunId", "SessionId"], recovery_imports)
        expect_type_error(copy, "an unaccepted run ID used as a helper",
                          'subagent.get_child(RunId(nil))',
                          ["Type mismatch", "RunId", "Helper"], helper_imports)
        expect_type_error(copy, "an ownership claim substituted for a typed helper",
                          'subagent.get_child(subagent.TreeClaim(RunId(nil), nil, 1))',
                          ["Type mismatch", "TreeClaim", "Helper"], helper_imports)
        expect_type_error(copy, "a number substituted for a tree counting policy",
                          'limit.set_agent_counting(limit.create_limits(), 1)',
                          ["Type mismatch", "AgentCounting", "Int"], "import dream_agent/limit")
        expect_type_error(copy, "a number supplied as a model-authored helper request",
                          'fn(parent, commands, registration) { '
                          'subagent.start_helper(parent, commands, agent: helper, '
                          'definition: registration, input: 2) }',
                          ["Type mismatch", "String", "Int"], helper_imports)
        expect_type_error(copy, "a wait without the requested return behavior",
                          'fn(commands: execution.RunStore(Nil, Nil, String, String)) { '
                          'execution.run_agent_until(execution.create_request(agent: helper) |> execution.set_input("hello"), '
                          'commands, by: Principal("lee", "lab", [])) }',
                          ["Incorrect arity", " - return_when"], command_imports)
        expect_type_error(copy, "an action tool using incompatible run services",
                          'fn(tool: Tool(Int)) { execution.create_request(agent: helper) |> execution.set_input("hello") '
                          '|> execution.add_action(ActionRef(nil), tool:) }',
                          ["Type mismatch", "Tool(Int)", "Tool(Nil)"], command_imports)

        expect_type_error(copy, "an amount-only cost cap",
                          'CostCap(amount: dollars(5))',
                          ["Incorrect arity", " - mode"],
                          "import dream_agent/limit.{CostCap}\n"
                          "import dream_agent/money.{dollars}")
        expect_type_error(copy, "a converted amount without its spending mode",
                          'ConvertedCostCap(amount: 500, conversion: conversion('
                          'unit: "credit", version: "fixture", convert: microdollars_to_int))',
                          ["Incorrect arity", " - mode"],
                          "import dream_agent/limit.{ConvertedCostCap}\n"
                          "import dream_agent/money.{conversion, microdollars_to_int}")

        expect_type_error(copy, "a local reply used as a durable disposition",
                          'fn(reply: Reply, key: ModelKey, attempt: ModelAttempt) { '
                          'Settled(key, attempt, reply) }',
                          ["Type mismatch", "AttemptOutcome", "Reply"],
                          "import dream_agent/driver.{Settled, type ModelKey}\n"
                          "import dream_agent/turn.{type Reply}\n"
                          "import dream_agent/provider.{type ModelAttempt}")
        expect_type_error(copy, "an action reference used as a billable attempt",
                          'Reconcile(ActionRef(nil))',
                          ["Type mismatch", "AttemptId", "ActionRef"],
                          "import dream_agent/driver.{Reconcile}\n"
                          "import dream_agent/action.{ActionRef}")

        event_imports = (
            "import dream_agent/event.{type Diagnostic, type Entry, type Subscription, "
            "type Update, type FeedId, type Cursor, type EventId, route_entry, start_updates}\n"
            "import gleam/erlang/process.{type Subject}"
        )
        expect_type_error(copy, "unchecked text wrapped as a public update",
                          'event.CheckedText("draft")',
                          ["Type mismatch", "ReleasedText", "String"], event_imports)
        expect_type_error(copy, "a forged checked display value",
                          'event.ReleasedText("draft")',
                          ["ReleasedText", "Use of private value"], event_imports)
        expect_type_error(copy, "raw tool arguments used as a checked reply",
                          'event.CheckedText(event.ToolInputDelta("call", "{}"))',
                          ["Type mismatch", "ReleasedText", "Diagnostic"], event_imports)
        expect_type_error(copy, "a terminal result used as a public disposition",
                          'event.RunFinished(Completed(TextOutput("raw")))',
                          ["Type mismatch", "ExecutionSummary", "Outcome"],
                          event_imports + "\nimport dream_agent/outcome.{Completed, TextOutput}")
        expect_type_error(copy, "a diagnostic sent through a public subscription",
                          'fn(public: Subscription(Update), draft: Entry(Diagnostic)) { '
                          'route_entry(public, draft) }',
                          ["Type mismatch", "Diagnostic", "Update"], event_imports)
        expect_type_error(copy, "a public update used as a diagnostic",
                          'fn(private: Subscription(Diagnostic), update: Entry(Update)) { '
                          'route_entry(private, update) }',
                          ["Type mismatch", "Diagnostic", "Update"], event_imports)
        expect_type_error(copy, "a diagnostic subject substituted at public registration",
                          'fn(feed: FeedId, private: Subject(Entry(Diagnostic))) { '
                          'start_updates(feed, fn(_, _) { Ok(Nil) }, by: Principal("lee", "red", []), to: private) }',
                          ["Type mismatch", "Diagnostic", "Update"], event_imports)
        expect_type_error(copy, "an event ID used as a feed cursor",
                          'fn(id: EventId) { let position: Cursor = id\n position }',
                          ["Type mismatch", "EventId", "Cursor"], event_imports)

        batch_imports = (
            "import dream_agent/batch.{type Controls, run_batch}\n"
            "import dream_agent/turn.{type StepRequest, type ToolBatch, type ToolBatchResult, type ModelWork}\n"
            "import dream_agent/provider.{type ModelResponse}"
        )
        expect_type_error(copy, "a tool batch without explicit read capacity",
                          'fn(step: StepRequest(ToolBatch, ToolBatchResult), controls: Controls(Nil)) { '
                          'run_batch(step, controls, Nil) }',
                          ["Incorrect arity", " - read_capacity"], batch_imports)
        expect_type_error(copy, "a model step submitted to a tool runner",
                          'fn(step: StepRequest(ModelWork, ModelResponse), controls: Controls(Nil)) { '
                          'run_batch(step, controls, Nil, read_capacity: 2) }',
                          ["Type mismatch", "ModelWork", "ToolBatch"], batch_imports)
        expect_type_error(copy, "service substitution after argument validation",
                          'fn(prepared: Prepared(String), call: ToolCall) { '
                          'run_prepared(prepared, call, 42) }',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/tool.{type Prepared, type ToolCall, run_prepared}")

        expect_type_error(copy, "a missing managed principal",
                          'StartCommand(agent: helper, input: "read")',
                          ["Incorrect arity", " - by"])
        expect_type_error(copy, "an unscoped caller",
                          'StartCommand(agent: helper, input: "read", by: "lee")',
                          ["Type mismatch", "Principal", "String"])

        expect_type_error(copy, "a raw agent name used as authority",
                          'create_binding(definition, reference: "support")',
                          ["Type mismatch", "AgentRef", "String"])
        expect_type_error(copy, "an unbound managed agent",
                          'StartCommand(agent: definition, input: "read", by: Principal("lee", "company", []))',
                          ["Type mismatch", "AgentBinding", "Agent("])
        expect_type_error(copy, "a mismatched managed input",
                          'StartCommand(agent: helper, input: 42, by: Principal("lee", "company", []))',
                          ["Type mismatch", "String", "Int"])

        expect_type_error(copy, "an attempt ID replacing an action reference",
                          "let action: ActionRef = AttemptId(nil)\n  action",
                          ["Type mismatch", "ActionRef", "AttemptId"],
                          "import dream_agent/action.{type ActionRef, AttemptId}")
        expect_type_error(copy, "a provider call ID replacing an action reference",
                          'let action: ActionRef = "provider-use"\n  action',
                          ["Type mismatch", "ActionRef", "String"],
                          "import dream_agent/action.{type ActionRef}")
        expect_type_error(copy, "a handler incompatible with its tool schema",
                          'tool(name: "a", description: "Example", input: integer_schema(), '
                          'run: fn(value, _call, _services) { Ok(text_output(value)) })',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/schema.{integer_schema}\n"
                          "import dream_agent/tool.{tool, text_output}")

        expect_type_error(copy, "a string passed to an integer agent",
                          'format_input(agent(name: "counter") |> model(Model("local", "x", ModelOptions([]))) '
                          '|> input(int.to_string), "lee")',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/provider.{Model, ModelOptions}\nimport gleam/int")
        expect_type_error(copy, "a tool with incompatible services",
                          'let operation: Tool(Int) = tool(name: "count", description: "Count", input: integer_schema(), '
                          'run: fn(_input, _call, _services) { Ok(text_output("done")) })\n'
                          '  add_tool(definition, operation)',
                          ["Type mismatch", "Int", "Nil"],
                          "import dream_agent/schema.{integer_schema}\n"
                          "import dream_agent/tool.{type Tool, tool, text_output}")

        expect_type_error(copy, "a typed turn with the wrong input",
                          'create_state(definition, input: 12, reference: "turn")',
                          ["Type mismatch", "String", "Int"],
                          "import dream_agent/turn.{create_state}")
        expect_type_error(copy, "a turn with an omitted input",
                          'create_state(definition, reference: "turn")',
                          ["Incorrect arity", " - input"],
                          "import dream_agent/turn.{create_state}")
        expect_type_error(copy, "a tool batch answering a model step",
                          'let state = create_state(definition, input: "hello", reference: "a")\n'
                          '  let assert Ok(NeedModel(request)) = get_plan(state)\n'
                          '  create_reply(request, result: Ok(ToolBatchResult([])))',
                          ["Type mismatch", "ModelResponse", "ToolBatchResult"],
                          "import dream_agent/turn.{create_state, get_plan, NeedModel, "
                          "create_reply, ToolBatchResult}")
        expect_type_error(copy, "a model response answering a tool step",
                          'let assert Ok(NeedTools(request)) = get_plan(create_state('
                          'definition, input: "hello", reference: "a"))\n'
                          '  create_reply(request, result: Ok(create_text_reply("done", '
                          'message_id: "answer", usage: Usage(1, 2, 0, 0, 1, 0))))',
                          ["Type mismatch", "ModelResponse", "ToolBatchResult"],
                          "import dream_agent/turn.{create_state, get_plan, NeedTools, create_reply}\n"
                          "import dream_agent/mock_model.{create_text_reply}\n"
                          "import dream_agent/usage.{Usage}")

        expect_type_error(copy, "a data answer used as an approval",
                          'let review: Approval = InputAnswer(int(1182))\n  review',
                          ["Type mismatch", "Approval", "InputAnswer"],
                          "import dream_agent/turn.{InputAnswer}\n"
                          "import gleam/json.{int}")
        expect_type_error(copy, "a data answer used as a stage result",
                          'let work = StageWork(DefinitionVersion("v1"),"lookup","order",int(1182))\n'
                          '  let state = create_stage_state(work, output: integer_schema(), reference:"one")\n'
                          '  let assert Ok(NeedStage(request)) = get_plan(state)\n'
                          '  create_reply(request, result: Ok(InputAnswer(int(1182))))',
                          ["Type mismatch", "StageResult", "InputAnswer"],
                          "import dream_agent/turn.{StageWork, create_stage_state, NeedStage, "
                          "get_plan, create_reply, InputAnswer}\n"
                          "import dream_agent/identity.{DefinitionVersion}\n"
                          "import dream_agent/schema.{integer_schema}\nimport gleam/json.{int}")

        codec_imports = (
            "import dream_agent/config.{Codec, Definition, add_agent, "
            "add_historical_agent, create_config}\n"
            "import dream_agent/identity.{DefinitionVersion}\n"
            "import gleam/dynamic/decode\nimport gleam/json"
        )
        expect_type_error(copy, "an incompatible input codec",
                          'add_agent(create_config(),helper,definition:Definition('
                          'DefinitionVersion("v1"),Codec(json.int,decode.int),'
                          'Codec(json.string,decode.string)))',
                          ["Type mismatch", "String", "Int"], codec_imports)
        expect_type_error(copy, "an incompatible historical output codec",
                          'add_historical_agent(create_config(),helper,definition:Definition('
                          'DefinitionVersion("v1"),Codec(json.string,decode.string),'
                          'Codec(json.int,decode.int)))',
                          ["Type mismatch", "String", "Int"], codec_imports)
        expect_type_error(copy, "a codec with incompatible encode and decode types",
                          'Codec(json.string,decode.int)',
                          ["Type mismatch", "String", "Int"], codec_imports)
        expect_type_error(copy, "a stored result substituted for a stored input",
                          'let output = StoredOutput(Pin(create_agent_ref(nil),'
                          'DefinitionVersion("version")),"private")\n'
                          '  let assert Ok(registry) = validate_config(create_config())\n'
                          '  restore_state(output,registry,reference:"run")',
                          ["Type mismatch", "StoredInput", "StoredOutput"],
                          "import dream_agent/config.{StoredOutput, Pin, "
                          "restore_state, validate_config, create_config}\n"
                          "import dream_agent/identity.{DefinitionVersion}")

        expect_type_error(copy, "an unchecked journal used as authorized history",
                          'get_messages(Selection([],set.new()))',
                          ["Type mismatch", "History", "Selection"],
                          "import dream_agent/history.{get_messages, Selection}\n"
                          "import gleam/set")
        expect_type_error(copy, "an unverified selection passed to the token counter",
                          'apply_compactions(Selection([],set.new()),[],'
                          'count_tokens: fn(_) { Ok(0) })',
                          ["Type mismatch", "History", "Selection"],
                          "import dream_agent/history.{Selection}\n"
                          "import dream_agent/compaction.{apply_compactions}\n"
                          "import gleam/set")
        expect_type_error(copy, "a tool proposal used to edit an observation",
                          'execution.ToolResultEdit([ToolUse("call","read",object([]))])',
                          ["Type mismatch", "ResultPart", "AssistantPart"],
                          "import dream_agent/message.{ToolUse}\n"
                          "import gleam/json.{object}")
        expect_type_error(copy, "an unpaired call inside a journal reply",
                          'Reply(Untraceable,[Sourced(Untraceable,'
                          'ToolUse("call","read",object([])))])',
                          ["Type mismatch", "ReplyPart", "AssistantPart"],
                          "import dream_agent/history.{Reply, Sourced, Untraceable}\n"
                          "import dream_agent/message.{ToolUse}\n"
                          "import gleam/json.{object}")

        expect_type_error(copy, "an approval used as a timeline",
                          'add_reminder(dream_access.ask(answered_by: dream_access.role("reader")), after: seconds(0))',
                          ["Type mismatch", "Approval", "ReviewSchedule"],
                          "import dream_agent/permission.{add_reminder}\n"
                          "import gleam/time/duration.{seconds}")
        expect_type_error(copy, "a question fallback on an approval",
                          'set_answer_after(dream_access.ask(answered_by: dream_access.role("reader")), after: seconds(0), with: Declined)',
                          ["Type mismatch", "Approval", "QuestionPolicy"],
                          "import dream_agent/question.{Declined, set_answer_after}\n"
                          "import gleam/time/duration.{seconds}")
        expect_type_error(copy, "a form answer granting approval",
                          'let grant: Approval = FormAnswer(object([]))\n  grant',
                          ["Type mismatch", "Approval", "Answer"],
                          "import dream_agent/question.{FormAnswer}\n"
                          "import gleam/json.{object}")
        expect_type_error(copy, "a provider call ID replacing a billable attempt ID",
                          'ModelAttempt("call", request())',
                          ["Type mismatch", "AttemptId", "String"],
                          "import dream_agent/provider.{type ModelRequest, ModelAttempt}\n"
                          "fn request() -> ModelRequest { panic }")
        runtime_imports = (
            "import dream_agent/config.{create_config}\n"
            "import dream_agent/runtime.{Isolated, RuntimeConfig, AllowRestarts, ShutdownGrace, ParkImmediately}"
        )
        expect_type_error(copy, "a runtime without an isolation probe",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'restart: AllowRestarts(1, 2), registry_shutdown: ShutdownGrace(3), idle: ParkImmediately)',
                          ["Incorrect arity", " - run_isolation_probe"], runtime_imports)
        expect_type_error(copy, "a runtime missing its idle policy",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart: AllowRestarts(1, 2), registry_shutdown: ShutdownGrace(3))',
                          ["Incorrect arity", " - idle"], runtime_imports)
        expect_type_error(copy, "a runtime missing its restart policy",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'registry_shutdown: ShutdownGrace(3), idle: ParkImmediately)',
                          ["Incorrect arity", " - restart"], runtime_imports)
        expect_type_error(copy, "a runtime missing its registry shutdown policy",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart: AllowRestarts(1, 2), idle: ParkImmediately)',
                          ["Incorrect arity", " - registry_shutdown"], runtime_imports)
        expect_type_error(copy, "a runtime with services incompatible with its agents",
                          'let agents: config.Config(Int) = create_config()\n'
                          '  RuntimeConfig(agents:, services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart: AllowRestarts(1, 2), registry_shutdown: ShutdownGrace(3), idle: ParkImmediately)',
                          ["Type mismatch", "Int", "Nil"], runtime_imports)
        expect_type_error(copy, "a schema reader for the wrong application services",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_services: Int) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart: AllowRestarts(1, 2), registry_shutdown: ShutdownGrace(3), idle: ParkImmediately)',
                          ["Type mismatch", "Int", "Nil"], runtime_imports)
        expect_type_error(copy, "an untyped schema read failure",
                          'RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Error("unavailable") }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart: AllowRestarts(1, 2), registry_shutdown: ShutdownGrace(3), idle: ParkImmediately)',
                          ["Type mismatch", "AgentError", "String"], runtime_imports)
        expect_type_error(copy, "a restart policy passed as a registry shutdown policy",
                          'let restart = AllowRestarts(1, 2)\n'
                          '  RuntimeConfig(agents: create_config(), services: Nil, '
                          'load_schema_version: fn(_) { Ok(1) }, '
                          'run_isolation_probe: fn(_) { Ok(Isolated) }, '
                          'restart:, registry_shutdown: restart, idle: ParkImmediately)',
                          ["Type mismatch", "RestartPolicy", "RegistryShutdown"], runtime_imports)
        expect_type_error(copy, "a runtime name for incompatible services",
                          'let name: RuntimeName(Int) = application_name()\n  name',
                          ["Type mismatch", "Int", "Nil"],
                          "import dream_agent/runtime.{type RuntimeName}\n"
                          "fn application_name() -> RuntimeName(Nil) { panic }")
        expect_type_error(copy, "a runtime name used as a stop handle",
                          'stop_runtime(application_name())',
                          ["Type mismatch", "RuntimeName", "Runtime"],
                          "import dream_agent/runtime.{type RuntimeName, stop_runtime}\n"
                          "fn application_name() -> RuntimeName(Nil) { panic }")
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
