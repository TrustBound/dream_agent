# Contributing to Dream Agent

Read [AGENTS.md](AGENTS.md) and [STANDARDS.md](STANDARDS.md) before changing code. Use a feature or fix branch from the current release branch. Include the issue ID in the commit scope, explain why the change matters and group related commits in a labeled pull request.

## Checks

On Linux run `python3 scripts/check-bubblewrap.py` with bubblewrap, a C compiler and static libc installed. CI runs this check as an ordinary user. It mounts a synthetic workspace and a fixed probe, keeps settings read-only and checks the writable directory after both a normal exit and a deliberate failure. The probe checks that no host network interface is visible. Before the failing exit a child locks the output file. The check observes both the launcher and the PID namespace process through a Linux process descriptor, then reacquires that lock before closing the control pipe or deleting the workspace. An unavailable host fails the check. This verifies host behavior only. The managed backend still needs a supervised process and cancellation handling.

On macOS run `escript scripts/check-seatbelt.escript` to verify the host before working on the Seatbelt backend. The fixture copies synthetic files through an Erlang port, checks denied reads and writes and removes its workspace. It requires Apple’s private loader profile and sandbox-exec. An unsupported host fails this explicit check. Linux CI does not verify macOS isolation. This fixture does not run application commands.

Install the versions in [CI](.github/workflows/ci.yml), Python with tomllib, Make and jq. Run `gleam deps download` and `make check`. The build treats warnings as errors, checks all source lines with Dream Test, verifies public examples and builds the documentation.

The storage checks need PostgreSQL server tools. Make `postgres`, `pg_ctl`, `initdb` and `psql` available in the same directory through PATH or `pg_config`. The runner also recognizes Postgres.app. Run as a regular user. Run `python3 scripts/check-storage.py` to exercise just the migrations. The check starts a disposable cluster with a private Unix socket and no TCP listener. It ignores application connection settings. It invokes the copy command in a temporary folder, compares every filename and byte, verifies a repeat copy and a future timestamp refusal, tests the copied up sections, runs each matching fixture from `test/sql`, reverses the migrations and reapplies them.

The isolated migration command tests use Dream Test’s 30-second VM timeout. The existing test runner deadline still applies to each test. Neither setting configures the application.

The journal isolation fixture reuses one connection across tenants. Both trees have the same owner and generation. It also tests the explicit organization predicates with a trusted runtime identity that can see both tenants, then checks that the privileged scope is gone after rollback.

After building documentation, `make check` verifies local page links and section targets in the rendered guides. To repeat that check, run `gleam docs build` followed by `python3 scripts/check-guide-links.py`. Give each contents link a matching HTML anchor in the guide. Gleam leaves Markdown headings without IDs.

A feature branch with a release-only Git pin must supply its actual review target. Save the JSON from `gh pr view --json title,body,labels` in `build/pull_request.json` and run `BASE=origin/release/1.0.0 PULL_REQUEST=build/pull_request.json make check`. Before opening a PR, use your proposed title, body and labels in that file. Use the same flags with `gleam run -m our_standards -- --base=origin/release/1.0.0 --pull-request=build/pull_request.json` to regenerate the standards files. Check the resulting changes into Git.

Run `python3 scripts/verify-checks.py` after a successful check to exercise the failure paths in a disposable copy. It changes an expectation, makes a README example stale, tries a missing principal, an unscoped caller, a raw agent name, an unbound agent and an incompatible input, and exposes an internal type. It also substitutes an attempt or provider call ID for an action reference, pairs a tool handler with the wrong schema, and attempts incompatible typed agent inputs and tool services. The turn fixtures omit or mistype input and exchange model and tool answers in both directions. Each must stop the build at the expected check.

## Tested snippets

Keep examples in test/snippets and exercise them through Dream Test. Copy the formatted example into the guide and doc comments. Run `gleam run -m dream_snippets` to check for drift.

## Review

Dream Quality generates instructions from Dream Standards. Never edit the generated sections by hand. Complete the generated checklist and review the actual CI run before merging. The Git dependency on Dream Quality is pinned only for development of this release. Replace it with a Hex dependency before publishing.

## Review the package inventory

After a successful `make check`, keep `build/package-inventory.json` with
`build/interface.json`, `build/standards.sarif` and the check log for that commit.
Compare each exported type and constructor with its defining module.
An empty constructor list means callers cannot construct that type directly.
Review the signature imports against the runtime dependencies. Match both lock
digests to the consumer and package manifests before using the compile results.
The log records downstream compilation and the intentionally invalid examples.
Inspect any exceptions in the standards report. Verify registration separately
with `make check-registration` before publication.
