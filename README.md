# Dream Agent

## What is Dream Agent?

Dream Agent provides building blocks for a harness you control. Inspect a typed request, decide which work to authorize and feed the result back to the agent. Standalone turns run without a database. The managed runtime adds supervised execution and recovery from a PostgreSQL journal.

## Features

- Build typed run requests, start automatic or manual work and check committed snapshots before advancing.
- Track run-tree and inherited budgets, count committed dispatches, and reconcile usage with explicit token and cost modes.
- Validate tool arguments before admission and run protected batches with explicit read capacity, ordered writes and correlated dispositions.
- Route typed run updates and developer diagnostics to separate subjects with current access checks and a single event origin.
- Check provider receipts, read stable step positions, recover a committed model step on a rebuilt turn and surface unresolved attempts without repeating a send.
- Start independent named runtimes directly or under a host supervisor, find registrations and stop a specific instance.
- Validate caller-supplied runtime supervision settings, agent registrations and installed schema before startup.
- Read scoped Anthropic and OpenAI rate headers while keeping configured allowances independent.
- Share provider turns fairly across organizations and honor Retry-After once per quota identity.
- Guard model dispatch before admission in offline configurations and serve recordings through a local playback provider.
- Match protected playback requests in order and identify the nearest exchange without exposing request data.
- Record provider-neutral model outcomes and play them back offline in recorded order. Passthrough leaves the selected file untouched.
- Migration 15 preserves the budget terms used by each new exposure across later budget edits. Supply the price version on insert. Earlier exposures retain an unknown historical mode.
- Resolve run and application overrides field by field and retain all inherited budget identities. Monetary caps require an explicit spending mode.
- Protect complete output fields and span labels with scoped secret filtering. Provider secret headers join the filter on registration.
- Preserve the cause, trigger, target and acceptance time of a wake-up as its disposition changes. Migration 14 adds a scoped enqueue function and protects the initial tree binding.
- Discover pending wake-ups on startup, reconnect and readiness changes. Migration 13 adds transaction-bound, payload-free PostgreSQL notifications and a scoped discovery function.
- Connect Claude and Converse streaming models through create_bedrock_provider with injected credentials, clock, model features and transport. Exhaustive RequestFault matches need UnsupportedTools, UnsupportedEffort and UnsupportedImage.
- Send Claude Messages over signed Bedrock requests and decode streaming replies with provider-bound thinking, explicit prefix checkpoints and separate cache usage.
- Decode split Bedrock event streams with checksum validation, typed headers, model chunks and provider exception handling.
- Sign Bedrock JSON requests with AWS Signature Version 4 using application credentials and OTP crypto. Keep transient headers separate from request records.
- Run a checked summary through model admission and preserve the ordered source identities of every input, including tool outcomes and hook-retained facts.
- Create plain or edited session branches with an authenticated editor, typed step checks, inherited corrections and an atomic audit. Durable stores need migration 12 and scoped read access to the edit links.
- Clear older tool results from authorized model input with caller-defined token measurements, protected tools and recent results. Keep the original journal and effect evidence intact.
- Resume explicitly stored OpenAI responses with scoped source checks and round-trip encrypted reasoning in private stateless history. Durable installations need migration 11.
- Read streamed OpenAI text and function calls with correlated terminal output, usage and typed incomplete or failed dispositions.
- Encode streamed OpenAI Responses requests with ordered input items and checked tool correlations.
- Route each model attempt through provider and budget admission, preserving typed failures and unresolved accounting outcomes.
- Collect choices, forms and link acknowledgements separately from tool authorization.
- Declare permission modes and plan reviewer timelines by exact Dream Access policy version.
- Flush journal batches under row security and check each tree claim before returning committed step receipts. Durable installations need migration 10.
- Encode Anthropic structured replies and per-tool strict inputs while retaining local schema checks.
- Preserve opaque Anthropic signatures and redacted blocks across authorized private journal round trips.
- Read streamed Anthropic text and tool replies with explicit stop reasons and cumulative usage.
- Encode streamed Anthropic Messages requests with typed tool definitions and correlated observations.
- Build versioned OpenTelemetry span descriptions for agent runs, model calls and tools.
- Rebuild model history for the current audience and keep the origin of each permitted part.
- Keep topic delivery, subject sessions and originating runs linked within one organization.
- Read incremental provider events across byte boundaries and reject incomplete responses.
- Validate typed agent registrations and recover pinned definitions without activating historical versions.
- Bind review evidence to the exact action and policy visible on a decision.
- Reload manual and automatic driver choices independently of worker ownership.
- Plan replay from pinned definitions, current permissions and action evidence without executing effects.
- Read authorized journal positions in order and fork by immutable source references.
- Keep each child attached to its own run tree, including across sessions.
- Record durable step starts and finish them once under the current run tree lease.
- Copy numbered SQL migrations into an application in UTC order and check the installed schema version.
- Link usage to billable attempts, retain unresolved costs and order events across a run tree.
- Record the review required by a harness, preserve prior decisions and track explicitly scheduled timers.
- Store scoped sessions, run trees and an append-only step journal with the first packaged PostgreSQL migration.

- Validate pinned stage results and collect typed input independently of authorization.
- Validate complete tool batches and return the next model request with results in proposal order.
- Read typed model answers and expose unexecuted tool requests in order.
- Bind replies to individual requests and reject unrelated or already consumed answers.
- Expose immutable state, typed step requests and replies, and inspection of model work without starting a server.
- Script ordered provider exchanges, observe complete requests and exercise tool proposals, text answers and typed failures without network access.
- Build and inspect model-backed agents with typed inputs, structured answers and ordered tools independently of the managed runtime.
- Define typed tools with call-scoped services, action identities, independent destination guarantees and optional read-only status queries.
- Bind managed agents to opaque Dream Access references, resolve current registrations and keep standalone definitions independent of authorization.
- Describe provider capabilities, pass private settings to independent adapters and correlate responses with usage, stop reasons and quota evidence.
- Build standalone agent values, scope managed starts to a principal and map typed execution outcomes and errors. Reason constructors now live in dream_agent/outcome.
- Round-trip typed message parts, provider data and tool outcomes through private journal JSON.
- Decode JSON against the same closed schema and locate failures by field and array index.
- Generate JSON Schema for typed records, optional fields, lists and string enums.
- Price usage by provider, model and price version, with separate cache rates.
- Store and add signed integer microdollars.
- Display exact charges including fractions of a cent.
- Keep a caller-defined unit and conversion version with the result.

## A Quick Example

[Try the five command-line apps](examples/agent_workshop/README.md) with local replies or [connect OpenAI or Anthropic](docs/guides/connect-a-model.md). Route a ticket, collect a missing detail, look up an order, search a shared handbook or review a refund. Set `DREAM_AGENT_PROVIDER=mock` to run without a provider key or database.

Start with an agent definition, its typed input and a reference for this execution. Inspect the plan before dispatching work. A tool proposal still requires authorization. The harness chooses how to execute it and persist the result.

### Inspect the first plan without a runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/first_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a> <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/docs/guides/getting-started.md#inspect-the-first-plan-without-a-runtime-"><img align="right" alt="Guide: Getting started with Dream Agent" title="Guide: Getting started with Dream Agent" src="https://img.shields.io/badge/%F0%9F%93%96_read-guide-blue.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type Plan, create_state, get_plan}
import dream_errors.{type Error}

pub fn first_plan(
  agent: Agent(services, input, output),
  value: input,
  reference reference: String,
) -> Result(Plan(output), Error(AgentError)) {
  create_state(agent, input: value, reference:) |> get_plan
}
```

For supervised execution, validate your registrations, schema and isolation checks when [creating a runtime name](docs/guides/getting-started.md#configure-managed-startup). Start that runtime once at application startup and share its handle with callers.

### Start a runtime for the calling process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a> <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/docs/guides/getting-started.md#start-a-runtime-for-the-calling-process-"><img align="right" alt="Guide: Getting started with Dream Agent" title="Guide: Getting started with Dream Agent" src="https://img.shields.io/badge/%F0%9F%93%96_read-guide-blue.svg?style=flat-square"></a>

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

## Installation

The first release is in development. Check out the release branch and run `make check` in the repository. After publication, install the package with `gleam add dream_agent`.

## Guides

[Getting started](docs/guides/getting-started.md) explains the example and its assumptions.

[Authorization for people and agents](docs/guides/authorization.md) shows how to check each participant independently.

## Requirements

CI uses Gleam 1.19.2 and Erlang/OTP 28 with native coverage. The runtime dependencies are `dream_access`, `dream_errors`, `dream_uuid`, `gleam_erlang`, `gleam_json`, `gleam_stdlib` and `gleam_time`. The standalone step API needs no database or managed runtime.

## About Dream

Part of the [Dream](https://github.com/TrustBound/dream) family of open-source Gleam packages, maintained by the Dream Team.

## Contributing

Read [Contributing](CONTRIBUTING.md) and the [generated instructions](AGENTS.md).

## License

[MIT](LICENSE)
