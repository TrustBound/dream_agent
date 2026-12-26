# Operate Dream Agent on the BEAM

[Start](#start) · [Control work](#controls) · [Inspect](#inspect) · [Drain](#drain) · [Recover](#recover)

Suppose node A is retiring while a helper is finishing a tool call. The lead is parked. Node B has spare capacity. The safe handoff depends on the committed tree claim, even when A shows no active lead.

This guide covers the managed runtime. A harness driving standalone steps owns its own persistence and scheduling. Each code block is a separate compiled example.

<a id="start"></a>

## Start the replacement node

Install the [durable schema](getting-started.html#install-the-durable-schema) before starting B. Check that the runtime can read its schema version and that the isolation probe runs with the actual application role. Resolve any mismatch before admitting work. Supply the restart, registry shutdown and idle policies explicitly.

### Validate managed startup before starting processes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/runtime_preflight.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{type Config, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type IdlePolicy, type Isolation, type RegistryShutdown, type RestartPolicy,
  RuntimeConfig, validate_runtime,
}
import dream_errors.{type Error}

pub fn runtime_preflight(
  agents: Config(services),
  services: services,
  load_schema_version: fn(services) -> Result(Int, Error(AgentError)),
  run_isolation_probe: fn(services) -> Result(Isolation, Error(AgentError)),
  restart: RestartPolicy,
  registry_shutdown: RegistryShutdown,
  idle: IdlePolicy,
) -> Result(Registry(services), Error(AgentError)) {
  RuntimeConfig(
    agents:,
    services:,
    load_schema_version:,
    run_isolation_probe:,
    restart:,
    registry_shutdown:,
    idle:,
  )
  |> validate_runtime
}
```


Create the runtime name once at boot. Start the runtime directly for a script or pass the child specification to the host supervisor for a service. Choose one startup path for the instance. Startup repeats the schema check. Give every live instance its own durable owner identity, including a replacement on the same BEAM node.

### Name a runtime at boot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/named_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type RuntimeConfig, type RuntimeName, create_runtime_name,
}
import dream_errors.{type Error}

pub fn named_definition(
  config: RuntimeConfig(services),
) -> Result(RuntimeName(services), Error(AgentError)) {
  create_runtime_name(config)
}
```

### Start a runtime for the calling process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, type RuntimeName, start_runtime}
import dream_errors.{type Error}

pub fn local_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  start_runtime(name)
}
```

### Attach the runtime to an application tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hosted_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/runtime.{type RuntimeName, build_runtime_child}
import gleam/otp/static_supervisor.{type Supervisor}
import gleam/otp/supervision.{type ChildSpecification, type Restart}

pub fn hosted_runtime(
  name: RuntimeName(services),
  restart: Restart,
) -> ChildSpecification(Supervisor) {
  build_runtime_child(name, restart:)
}
```


<a id="controls"></a>

## Control work before admission

Resolve run overrides against the registered controls and inherited budgets. Handle a validation error before scheduling work. The example builds a registry to show the resolution order. In a running service use the registry bound to that runtime.

### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/config.{
  create_config, create_controls, require_controls, set_budget, set_defaults,
  set_limits, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Budget, type InheritedBudget, type Limits, type ResolvedControls,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn managed_controls(
  tree: Budget,
  defaults defaults: Limits,
  overrides run: Limits,
  inherited inherited: List(InheritedBudget(identity)),
) -> Result(ResolvedControls(identity), Error(AgentError)) {
  let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
  use registry <- try(
    create_config() |> set_defaults(settings) |> validate_config,
  )
  create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
}
```


Keep the run process allowance separate from tool and named application allowances. Lua has its own worker budget. The BEAM checks the heap at garbage collection, so observed memory can exceed the configured allowance. A process killed for an unknown reason remains an interruption. Only evidence for that exact worker can establish a memory stop.

Add capacity by registering available slots on B. Subscribe before scanning for durable wakes. Scan again on startup, reconnection, capacity changes, release and expiry. A notification can be missed and a reserved slot may belong to work already in flight. Reconcile its claim receipt before trying to start another worker.

### Dispatch according to the persisted driver <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_claim.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/outcome.{type Driver}
import dream_agent/wakeup.{
  type ClaimStore, type DispatchFailure, type DispatchOutcome, run_ready_work,
}

pub fn drive_claim(
  target: target,
  store: ClaimStore(target, slot, #(Driver, claim), problem),
  start: fn(slot, claim) -> Result(Nil, problem),
) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
  run_ready_work(target, store, start:)
}
```


For a manual claim, return control to the manual driver. For an unconfirmed start, keep the reservation and inspect the original receipt. Scaling out does not allow B to run a second copy of A's tree.

<a id="inspect"></a>

## Inspect the right node

Query A and B separately with current operator authority. Only an applied result contains the authorized rows for that runtime and organization. A stopped or replaced handle can return `RuntimeNotFound`. Resolve the current instance before sampling again.

### Read local activity under current operator authority <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_workers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type LiveAccess, type LiveRun, type Runtime, get_live_runs,
}
import dream_errors.{type Error}

pub fn observe_workers(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  operator: Principal,
) -> Result(ManagedResult(List(LiveRun)), Error(AgentError)) {
  get_live_runs(runtime, access, by: operator)
}
```


| Observation | What to check next |
|---|---|
| No lead on A | Look for a warm or working child and read the tree claim. |
| A worker's mailbox grows | Compare queued messages with the change in BEAM reductions for that same process. Check provider waits separately. |
| Memory grows | Inspect the worker's byte count and its applicable budget. Verify termination evidence before assigning a cause. |
| B appears idle | Check admission, available slots, ready wakes and claims left by prior owners. |

For periodic observations, bind the timer to the operator and runtime. Supply a fresh transaction and observation time at each tick. Export only applied measurements after commit. The harness chooses the destination. Keep prompts, arguments, run IDs and raw paths out of metric labels. Stop the registered source and drain outstanding callbacks when retiring the instance.

### Register and release a measurement source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/metric_source.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/runtime.{
  type MetricSource, type MetricTimer, type Runtime, start_metrics, stop_metrics,
}

pub fn register_source(
  runtime: Runtime(services),
  timer: MetricTimer(transaction, handle, problem),
  operator: Principal,
) -> Result(MetricSource(handle, problem), problem) {
  start_metrics(runtime, timer, by: operator)
}

pub fn release_source(
  source: MetricSource(handle, problem),
) -> Result(Nil, problem) {
  stop_metrics(source)
}
```


<a id="drain"></a>

## Drain A while the helper finishes

1. Check authority over the entire instance. A single tenant's operator permission cannot authorize a shared server drain.
2. Bind the live handle to its owner ID. In the store transaction record the audit reference and call `agent_begin_drain`. The admission path must hold the matching `agent_require_admission` lock through acceptance.
3. Confirm the applied receipt after commit. If admission won the lock first, account for that admitted work. If drain won first, the new admission must fail.

### Close runtime intake <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/close_intake.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type DrainReceipt, type DrainStore, type Runtime, start_drain,
}
import dream_errors.{type Error}

pub fn close_intake(
  runtime: Runtime(services),
  store: DrainStore(services, transaction),
  operator: Principal,
) -> Result(ManagedResult(DrainReceipt), Error(AgentError)) {
  start_drain(runtime, store, by: operator)
}
```


The receipt confirms closed intake. Keep renewing A's tree claim while the child finishes or remains warm. Flush steps, usage and remaining triggers. Record each clean process exit with its original process ID and current generation. Release the tree only after the last registration permits it. On rollback, continue renewal under the original claim.

For an individual waiting worker, `agent_park_process` returning false means the exit was recorded while another registration retained ownership. True means the tree was released. Wait for commit before discarding state. Neither result increments the crash count.

Once the tree is released, B can claim it with a new generation. Remove the retired runtime through its host supervisor so the restart policy does not bring A back.

<a id="recover"></a>

## Recover after a lost connection or node

If A disappeared without recording a release, B must establish ownership from the database. Recheck expiry under the tree lock. Fence every write with the current generation. An old worker cannot complete a step under a replacement claim.

| Evidence | Operator action |
|---|---|
| Committed `parked`, `transferred` or `drained` exit | Preserve the clean exit and its existing crash count. |
| Lost lease without exit evidence | Reconcile registered processes individually. Do not classify the entire tree as crashed. |
| Confirmed process crash | Record it once against that run. Replaying its exit must not charge another crash. |
| Crash threshold reached | Commit the pending failure and let the current owner finish it with `agent_finish_crash`. Preserve any run already closed. |

Load the run, registered process facts, journal and eligible wakes under current authority. Restore the pinned version even if the registry now serves another version for new calls.

### Restore a run from authorized journal facts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type Recovery, type Snapshot, restore_run}
import dream_errors.{type Error}

pub fn recover_journal(
  committed: Snapshot(output),
) -> Result(Recovery(output), Error(AgentError)) {
  restore_run(committed)
}
```


Inspect replay instructions before admission. Leave closed runs closed and unsatisfied waits parked. A manual run still needs an explicit advance. For an unresolved external effect, use a read-only status lookup with the stable action reference when available. A new ownership generation does not establish whether the destination applied the action.

### Verify the handoff

Run `make check` from the package checkout with PostgreSQL available. The storage fixtures exercise both admission and drain lock orders, renewal blocked through expiry, parked leads with active children and takeover after lost acknowledgement. The observable checks are one current claim, preserved journal receipts and rejection of stale writes. These fixtures verify coordination behavior. Measure throughput and capacity with the deployment's actual workload.

### Measure journal and queue contention

Run `python3 scripts/check-storage.py --load-runs 500` from the package checkout to reproduce the design example with 500 independent run trees. Supply the workload size explicitly. The ordinary storage check omits this measurement. The test starts a disposable local PostgreSQL server and makes no provider calls.

The writer commits a start batch and a finish batch. Each finish includes usage, audit, public and diagnostic events and a wake. Throughput counts both journal boundaries and includes client round trips and receipt checks. With no listener present, the writer disconnects. A new scoped connection must rediscover every trigger. The time from acknowledgement through rediscovery includes reconnection and query overhead.

Two connections then contend for the same wakes. PostgreSQL must report a blocked contender before the first connection commits. The second must win none. A separate race uses the shared reservation terms from the storage tests. One attempt reserves the available budget and the other connection must fail to reserve it again across the loaded trees. Contention timings include connection setup and the lock barrier.

On a local arm64 Mac with 10 logical CPUs and PostgreSQL 16.2, one run committed 1,000 journal boundaries in 0.929 seconds. Rediscovery took 11.7 ms and the competing claims took 146 ms. These observations describe that sample. They exclude provider work, network latency between hosts and time spent collecting a batch. Measure your own workload before planning capacity.

The test keeps all durable records synchronous. It provides no evidence that deferring a rebuildable projection would improve the bottleneck. Leave write-behind disabled.
