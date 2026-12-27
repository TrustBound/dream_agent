# Optional Luerl runtime

Dream Agent temporarily vendors [TrustBound/luerl at aa44d99](https://github.com/TrustBound/luerl/tree/aa44d99cdfb3df13dea5a0bf076f7d49c0698a65), derived from [Robert Virding’s Luerl](https://github.com/rvirding/luerl). The Erlang application is still named `luerl`. Build this directory with Rebar3 and put the resulting application on the runtime code path only for applications using Lua. The standalone Gleam package has no interpreter dependency. Do not load a second Luerl implementation on that path.

## Source and licensing

The snapshot includes the original `src` and `include` directories, OTP compiler settings in `rebar.config.script`, `VERSION` and the [Apache 2.0 license](deps/luerl/LICENSE). All are copied verbatim from commit `aa44d99cdfb3df13dea5a0bf076f7d49c0698a65`. The local `rebar.config` keeps compilation settings and omits the upstream publishing and documentation plugins. Rebar3 generates the parser and scanner from the shipped grammar files. Their generated Erlang sources stay out of Git. The logo, examples, legacy documentation, release machinery, built products and upstream test suite remain in the linked fork.

Dream Quality treats `deps` as third-party code. The normal Dream rules still apply to Dream-owned files. Run `python3 verify_source.py` before building to verify all tracked dependency bytes against `luerl.sha256`. The manifest includes the two local build files. When updating the interpreter, compare the imported files with their source Git objects and review changes before regenerating the manifest.

## Refresh the snapshot

Start from a clean Dream Agent checkout. Review the intended commit in
[TrustBound/luerl](https://github.com/TrustBound/luerl) and confirm its full
ID independently. From this directory run
`python3 -B refresh_source.py /path/to/luerl FULL_COMMIT_ID`.
The tool trusts your selection of repository and commit. It reads Git objects
without executing fork code or including working tree changes.

The tool verifies the current snapshot, stages the selected files and preserves
Dream's local `.gitignore` and `rebar.config`. It replaces both source trees,
including removals, drops generated parser output and updates the hashes and
both commit references. Review `git status --short` for new files as well as
the diff. Check license and compiler changes before running fork code. Run
`python3 -B test_refresh.py` here and `make test` at the repository root
from a clean build. Commit the entire reviewed snapshot together. Refreshing
does not fetch, commit or publish anything.

## Replacement

Track upstream [deadline handling](https://github.com/rvirding/luerl/pull/243), [worker exits](https://github.com/rvirding/luerl/pull/244) and [reply matching](https://github.com/rvirding/luerl/pull/245). Before switching to an upstream release, verify the entire Dream contract. The fork also supplies isolated initialization, per-string allocation checks, explicit work sampling, monitored waits, owner lifetime and result decoding in the worker. Check the application against an empty build directory, run the integration tests and the full workflow and replay suite, then replace the snapshot and its local build configuration together. No fork package is planned on Hex.
