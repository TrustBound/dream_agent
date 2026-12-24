//// Verify startup, isolation and recovery through the public runtime API.

import dream_access.{create_agent_ref}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/config.{
  type Pin, type Registry, type StoredOutput, Pin, StoredOutput, add_agent,
  add_child, add_provider, add_registration, create_config, create_registration,
  find_active_pin, restore_state, serialize_input, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  DuplicateAgentName, DuplicateProvider, ExposedProbe, HiddenProbe,
  InactivePolicy, InvalidRegistryShutdown, InvalidRestartCount,
  InvalidRestartPeriod,
}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/migration.{schema_version}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{
  type Reason, ConfigInvalid, IsolationFailed, OwnershipLost, RuntimeNotFound,
  RuntimeStartFailed, RuntimeStopFailed, SchemaOutOfDate,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/runtime.{
  type Isolation, type RegistryShutdown, type RestartPolicy, type Runtime,
  type RuntimeConfig, type RuntimeName, Isolated, RegistryShutdown,
  RestartPolicy, RuntimeConfig, Unsafe,
}
import dream_agent/turn.{
  type Plan, NeedModel, Produced, apply_reply, create_reply, get_plan,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error, Failed, get_cause}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/erlang/process.{
  type Pid, type Subject, Killed, kill, new_subject, receive_forever, self, send,
  spawn_unlinked,
}
import gleam/erlang/reference.{type Reference}
import gleam/option.{None}
import gleam/otp/actor.{InitExited, InitFailed}
import gleam/otp/static_supervisor.{
  OneForOne, add, new, restart_tolerance, start,
}
import gleam/otp/supervision.{Temporary, Transient}
import snippets/adapter.{adapter}
import snippets/hosted_runtime.{hosted_runtime}
import snippets/local_runtime.{local_runtime}
import snippets/locate_runtime.{locate_runtime}
import snippets/named_definition.{named_definition}
import snippets/registered.{text_definition}
import snippets/runtime_preflight.{runtime_preflight}
import snippets/runtime_snapshot.{runtime_snapshot}
import snippets/stop_selected.{stop_selected}

type Selection =
  Result(Pin, Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Managed runtime", [
    it("refuse a negative restart count before any schema read", fn() {
      // Act
      let actual = invalid(RestartPolicy(-1, 7), RegistryShutdown(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartCount(-1)))))
      |> or_fail_with(
        "Expected the operation to refuse a negative restart count before any schema read",
      )
    }),
    it("reject a zero restart period before any schema read", fn() {
      // Act
      let actual = invalid(RestartPolicy(2, 0), RegistryShutdown(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartPeriod(0)))))
      |> or_fail_with(
        "Expected the operation to reject a zero restart period before any schema read",
      )
    }),
    it("reject a negative restart period before any schema read", fn() {
      // Act
      let actual = invalid(RestartPolicy(2, -1), RegistryShutdown(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartPeriod(-1)))))
      |> or_fail_with(
        "Expected the operation to reject a negative restart period before any schema read",
      )
    }),
    it(
      "reject a negative shutdown instead of letting it become an infinite wait",
      fn() {
        // Act
        let actual = invalid(RestartPolicy(2, 7), RegistryShutdown(-1))

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ConfigInvalid(InvalidRegistryShutdown(-1)))))
        |> or_fail_with(
          "Expected the operation to reject a negative shutdown instead of letting it become an infinite wait",
        )
      },
    ),
    it(
      "reject a duplicate active name inside a tree before a schema read",
      fn() {
        // Arrange
        let original = settings("existing", unexpected)
        let nested =
          agent(name: "single")
          |> model(Model("example", "local", ModelOptions([])))
          |> create_binding(reference: create_agent_ref(max))
        let version = text_definition(DefinitionVersion("new"))
        let tree =
          create_registration(binding(), definition: version)
          |> add_child(create_registration(nested, definition: version))
        let agents =
          create_config() |> add_provider(adapter()) |> add_registration(tree)

        // Act
        let actual =
          runtime_preflight(
            agents,
            Nil,
            unexpected,
            unexpected_probe,
            original.restart,
            original.registry_shutdown,
          )

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ConfigInvalid(DuplicateAgentName("single")))))
        |> or_fail_with(
          "Runtime preflight must reject the nested duplicate before accessing storage",
        )
      },
    ),
    it("reject invalid registration before a schema read", fn() {
      // Arrange
      let invalid_config =
        create_config() |> add_provider(adapter()) |> add_provider(adapter())

      // Act
      let actual =
        runtime_preflight(
          invalid_config,
          Nil,
          unexpected,
          unexpected_probe,
          RestartPolicy(1, 6),
          RegistryShutdown(20),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(DuplicateProvider("example")))))
      |> or_fail_with(
        "Expected the operation to reject invalid registration before a schema read",
      )
    }),
    it("preserve a typed schema read failure", fn() {
      // Arrange
      let reason = problem(OwnershipLost)

      // Act
      let actual =
        runtime_preflight(
          create_config(),
          reason,
          fn(error) { Error(error) },
          unexpected_probe,
          RestartPolicy(1, 7),
          RegistryShutdown(4),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to preserve a typed schema read failure",
      )
    }),
    it("stop before probing an outdated schema", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", stale),
          run_isolation_probe: unexpected_probe,
        )
      let assert Ok(name) = named_definition(config)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with("An old schema cannot run the new isolation probe")
    }),
    it("refuse to start when another tenant can see the test row", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          run_isolation_probe: exposed,
        )
      let assert Ok(name) = named_definition(config)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(ExposedProbe))))
      |> or_fail_with("A cross-tenant read must prevent startup")
    }),
    it("leave the name unregistered on a failed isolation probe", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          run_isolation_probe: exposed,
        )
      let assert Ok(name) = named_definition(config)
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with("A failed isolation check cannot leave a visible runtime")
    }),
    it("report that a tenant cannot read its own test row", fn() {
      // Act
      let actual = preflight(Ok(Unsafe(HiddenProbe)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(HiddenProbe))))
      |> or_fail_with("A hidden probe cannot establish isolation")
    }),
    it("refuse an inactive owner policy", fn() {
      // Act
      let actual = preflight(Ok(Unsafe(InactivePolicy)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(InactivePolicy))))
      |> or_fail_with("The owner must also be subject to the tenant policy")
    }),
    it("preserve an isolation adapter failure", fn() {
      // Arrange
      let failure = problem(OwnershipLost)

      // Act
      let actual = preflight(Error(failure))

      // Assert
      actual
      |> should
      |> be_equal(Error(failure))
      |> or_fail_with("A failed probe cannot be treated as success")
    }),
    it("repeat the isolation check on a hosted restart", fn() {
      // Act
      let actual = restart_after_exposure()

      // Assert
      actual
      |> should
      |> be_equal(#(
        "Another tenant could read the probe",
        Error(problem(RuntimeNotFound)),
      ))
      |> or_fail_with("Old probe success cannot authorize a new supervisor")
    }),
    it("reject a stale installed schema", fn() {
      // Act
      let actual = check_schema(schema_version - 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to reject a stale installed schema",
      )
    }),
    it("reject an unknown future schema", fn() {
      // Act
      let actual = check_schema(schema_version + 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version + 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to reject an unknown future schema",
      )
    }),
    it(
      "allow explicitly supplied zero restarts and immediate worker shutdown",
      fn() {
        // Arrange
        let assert Ok(empty) = validate_config(create_config())

        // Act
        let actual = check_schema(schema_version)

        // Assert
        actual
        |> should
        |> be_equal(Ok(empty))
        |> or_fail_with(
          "Expected the operation to allow explicitly supplied zero restarts and immediate worker shutdown",
        )
      },
    ),
    it("keep the same agent identity isolated in independent registries", fn() {
      // Act
      let actual = pins()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("one"))),
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("two"))),
      ))
      |> or_fail_with(
        "Expected the operation to keep the same agent identity isolated in independent registries",
      )
    }),
    it(
      "run a registered agent turn without a team, scheduler or supervisor agent",
      fn() {
        // Arrange
        let registry = single("one")

        // Act
        let actual = finish(registry)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Produced(StoredOutput(
              Pin(create_agent_ref(nil), DefinitionVersion("one")),
              "\"done\"",
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to run a registered agent turn without a team, scheduler or supervisor agent",
        )
      },
    ),
    it("refuse to name an invalid registration before reading storage", fn() {
      // Arrange
      let agents =
        create_config() |> add_provider(adapter()) |> add_provider(adapter())
      let settings =
        RuntimeConfig(
          agents,
          Nil,
          unexpected,
          unexpected_probe,
          RestartPolicy(1, 3),
          RegistryShutdown(7),
        )

      // Act
      let actual = named_definition(settings)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(DuplicateProvider("example")))))
      |> or_fail_with(
        "Expected the operation to refuse to name an invalid registration before reading storage",
      )
    }),
    it("leave a new name unregistered before startup", fn() {
      // Arrange
      let name = named("one")

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to leave a new name unregistered before startup",
      )
    }),
    it("return the schema failure to the direct caller", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", stale))

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to return the schema failure to the direct caller",
      )
    }),
    it("leave no registration after a failed preflight", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", stale))
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to leave no registration after a failed preflight",
      )
    }),
    it("report an exited startup process without killing its caller", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", interrupted))

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeStartFailed(InitExited(Killed)))))
      |> or_fail_with(
        "Expected the operation to report an exited startup process without killing its caller",
      )
    }),
    it("give OTP a safe message for a failed schema read", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", private_failure))
      let child = hosted_runtime(name, Temporary)

      // Act
      let actual = child.start()

      // Assert
      actual
      |> should
      |> be_equal(Error(InitFailed("Run ownership changed")))
      |> or_fail_with(
        "Expected the operation to give OTP a safe message for a failed schema read",
      )
    }),
    it("keep the runtime alive when a linked schema reader exits", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", read_from_helper))
      let assert Ok(runtime) = local_runtime(name)

      // Act
      let actual = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected the selected runtime to survive the reader's linked helper",
      )
    }),
    it("return the running instance from its name", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(runtime) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(runtime))
      |> or_fail_with(
        "Expected the operation to return the running instance from its name",
      )
    }),
    it(
      "run the selected registration from a standalone supervised runtime",
      fn() {
        // Arrange
        let assert Ok(runtime) = local_runtime(named("one"))

        // Act
        let actual = finish(runtime_snapshot(runtime))

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Produced(StoredOutput(
              Pin(create_agent_ref(nil), DefinitionVersion("one")),
              "\"done\"",
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to run the selected registration from a standalone supervised runtime",
        )
      },
    ),
    it("keep equal agent references isolated across running supervisors", fn() {
      // Act
      let actual = running_pins()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("one"))),
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("two"))),
      ))
      |> or_fail_with(
        "Expected the operation to keep equal agent references isolated across running supervisors",
      )
    }),
    it("reject duplicate startup without taking down the calling process", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(_) = local_runtime(name)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeStartFailed(InitFailed("shutdown")))))
      |> or_fail_with(
        "Expected the operation to reject duplicate startup without taking down the calling process",
      )
    }),
    it("leave the first runtime available after a duplicate start", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(first) = local_runtime(name)
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(first))
      |> or_fail_with(
        "Expected the operation to leave the first runtime available after a duplicate start",
      )
    }),
    it("return after the selected registry exits", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(runtime) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(runtime)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to return after the selected registry exits",
      )
    }),
    it("keep a sibling running when another runtime stops", fn() {
      // Arrange
      let second = named("two")
      let assert Ok(sibling) = local_runtime(second)
      let assert Ok(first) = local_runtime(named("one"))
      let assert Ok(Nil) = stop_selected(first)

      // Act
      let actual = locate_runtime(second)

      // Assert
      actual
      |> should
      |> be_equal(Ok(sibling))
      |> or_fail_with(
        "Expected the operation to keep a sibling running when another runtime stops",
      )
    }),
    it("refuse a stale stop without terminating the replacement", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(first) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(first)
      let assert Ok(second) = local_runtime(name)
      let assert Error(failure) = stop_selected(first)
      let assert RuntimeStopFailed(_) = get_cause(failure).reason

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(second))
      |> or_fail_with(
        "Expected the operation to refuse a stale stop without terminating the replacement",
      )
    }),
    it("remove the registry when a direct owner exits normally", fn() {
      // Act
      let actual = after_owner_exit()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to remove the registry when a direct owner exits normally",
      )
    }),
    it("restore the same root after restarting its registry worker", fn() {
      // Arrange
      let name = named("one")
      let host = start_host(name)
      let assert Ok(first) = locate_runtime(name)

      // Act
      let actual = after_worker_restart(host, name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(first))
      |> or_fail_with(
        "Expected the operation to restore the same root after restarting its registry worker",
      )
    }),
    it("recheck the installed schema for a hosted restart", fn() {
      // Act
      let actual = host_restart()

      // Assert
      actual
      |> should
      |> be_equal(#(
        "Storage schema is out of date",
        Error(problem(RuntimeNotFound)),
      ))
      |> or_fail_with(
        "Expected the operation to recheck the installed schema for a hosted restart",
      )
    }),
    it("pass the supplied shutdown interval to the registry worker", fn() {
      // Act
      let actual = worker_shutdown()

      // Assert
      actual
      |> should
      |> be_equal(7)
      |> or_fail_with(
        "Expected the operation to pass the supplied shutdown interval to the registry worker",
      )
    }),
  ])
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn invalid(
  restart: RestartPolicy,
  shutdown: RegistryShutdown,
) -> Result(Registry(Nil), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    Nil,
    unexpected,
    unexpected_probe,
    restart,
    shutdown,
  )
}

fn healthy(_: services) -> Result(Isolation, Error(AgentError)) {
  Ok(Isolated)
}

fn exposed(_: Nil) -> Result(Isolation, Error(AgentError)) {
  Ok(Unsafe(ExposedProbe))
}

fn unexpected_probe(_: services) -> Result(Isolation, Error(AgentError)) {
  panic as "Settings, registration and schema checks must run before the isolation probe"
}

fn preflight(
  observation: Result(Isolation, Error(AgentError)),
) -> Result(Registry(Nil), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    Nil,
    current_schema,
    fn(_) { observation },
    RestartPolicy(1, 3),
    RegistryShutdown(7),
  )
}

fn unexpected(_services: Nil) -> Result(Int, Error(AgentError)) {
  panic as "Invalid registration must fail before reading the database"
}

fn check_schema(version: Int) -> Result(Registry(Int), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    version,
    Ok,
    healthy,
    RestartPolicy(0, 1),
    RegistryShutdown(0),
  )
}

fn binding() -> AgentBinding(Nil, String, String) {
  agent(name: "single")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(nil))
}

fn settings(
  version: String,
  reader: fn(Nil) -> Result(Int, Error(AgentError)),
) -> RuntimeConfig(Nil) {
  let agents =
    create_config()
    |> add_agent(
      binding(),
      definition: text_definition(DefinitionVersion(version)),
    )
    |> add_provider(adapter())
  RuntimeConfig(
    agents,
    Nil,
    reader,
    healthy,
    RestartPolicy(1, 3),
    RegistryShutdown(7),
  )
}

fn single(version: String) -> Registry(Nil) {
  let config = settings(version, current_schema)
  let assert Ok(registry) =
    runtime_preflight(
      config.agents,
      config.services,
      config.load_schema_version,
      config.run_isolation_probe,
      config.restart,
      config.registry_shutdown,
    )
  registry
}

fn current_schema(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(schema_version)
}

fn stale(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(schema_version - 1)
}

fn interrupted(_services: Nil) -> Result(Int, Error(AgentError)) {
  kill(self())
  Ok(schema_version)
}

fn private_failure(_services: Nil) -> Result(Int, Error(AgentError)) {
  Error(Failed(
    "private connection details",
    AgentError(None, None, OwnershipLost),
  ))
}

fn named(version: String) -> RuntimeName(Nil) {
  let assert Ok(name) = named_definition(settings(version, current_schema))
  name
}

fn running_pins() -> #(Selection, Selection) {
  let assert Ok(first) = local_runtime(named("one"))
  let assert Ok(second) = local_runtime(named("two"))
  let key = create_agent_ref(nil)
  #(
    find_active_pin(key, runtime_snapshot(first)),
    find_active_pin(key, runtime_snapshot(second)),
  )
}

fn pins() -> #(Selection, Selection) {
  let key = create_agent_ref(nil)
  #(find_active_pin(key, single("one")), find_active_pin(key, single("two")))
}

fn finish(
  registry: Registry(Nil),
) -> Result(Plan(StoredOutput), Error(AgentError)) {
  let input =
    serialize_input(
      "start",
      binding(),
      definition: text_definition(DefinitionVersion("one")),
    )
  let assert Ok(state) = restore_state(input, registry, reference: "turn")
  let assert Ok(NeedModel(request)) = get_plan(state)
  let answer =
    create_text_reply(
      "done",
      message_id: "example",
      usage: Usage(1, 1, 0, 0, 1, 0),
    )
  let assert Ok(done) =
    apply_reply(state, create_reply(request, result: Ok(answer)))
  get_plan(done)
}

fn after_owner_exit() -> Result(Runtime(Nil), Error(AgentError)) {
  let channel = new_subject()
  let assert Ok(name) =
    named_definition(settings("one", fn(_) { report_parent(channel) }))
  let _owner = spawn_unlinked(fn() { own_tree(name, channel) })
  let parent = receive_forever(channel)
  let owner = receive_forever(channel)
  release_owner(parent, owner)
  locate_runtime(name)
}

fn report_parent(channel: Subject(Pid)) -> Result(Int, Error(AgentError)) {
  send(channel, self())
  Ok(schema_version)
}

fn own_tree(name: RuntimeName(Nil), channel: Subject(Pid)) -> Nil {
  let assert Ok(_) = local_runtime(name)
  send(channel, self())
  await_release()
}

fn start_host(name: RuntimeName(Nil)) -> Pid {
  let assert Ok(outer) =
    new(strategy: OneForOne)
    |> restart_tolerance(intensity: 1, period: 3)
    |> add(hosted_runtime(name, Temporary))
    |> start
  outer.pid
}

fn after_worker_restart(
  host: Pid,
  name: RuntimeName(Nil),
) -> Result(Runtime(Nil), Error(AgentError)) {
  restart_registry(host)
  let restored = locate_runtime(name)
  stop_host(host)
  restored
}

fn worker_shutdown() -> Int {
  let host = start_host(named("one"))
  let milliseconds = registry_shutdown(host)
  stop_host(host)
  milliseconds
}

fn host_restart() -> #(String, Result(Runtime(Nil), Error(AgentError))) {
  let reader = schema_reader(schema_version)
  let assert Ok(name) =
    named_definition(settings("one", fn(_) { Ok(read_version(reader)) }))
  restart_host(name, reader)
}

fn restart_after_exposure() -> #(
  String,
  Result(Runtime(Nil), Error(AgentError)),
) {
  let reader = schema_reader(schema_version)
  let config =
    RuntimeConfig(..settings("one", current_schema), run_isolation_probe: fn(_) {
      observe_policy(reader)
    })
  let assert Ok(name) = named_definition(config)
  restart_host(name, reader)
}

fn observe_policy(reader: Reference) -> Result(Isolation, Error(AgentError)) {
  case read_version(reader) == schema_version {
    True -> Ok(Isolated)
    False -> Ok(Unsafe(ExposedProbe))
  }
}

fn restart_host(
  name: RuntimeName(Nil),
  reader: Reference,
) -> #(String, Result(Runtime(Nil), Error(AgentError))) {
  let assert Ok(outer) =
    new(strategy: OneForOne)
    |> restart_tolerance(intensity: 1, period: 3)
    |> add(hosted_runtime(name, Transient))
    |> start
  let failure = restart_under_stale_schema(outer.pid, reader)
  let missing = locate_runtime(name)
  stop_host(outer.pid)
  #(failure, missing)
}

@external(erlang, "dream_agent_runtime_fixture", "release_owner")
fn release_owner(parent: Pid, owner: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "await_release")
fn await_release() -> Nil

@external(erlang, "dream_agent_runtime_fixture", "restart_registry")
fn restart_registry(host: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "stop_host")
fn stop_host(host: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "registry_shutdown")
fn registry_shutdown(host: Pid) -> Int

@external(erlang, "dream_agent_runtime_fixture", "schema_reader")
fn schema_reader(version: Int) -> Reference

@external(erlang, "dream_agent_runtime_fixture", "read_version")
fn read_version(reader: Reference) -> Int

@external(erlang, "dream_agent_runtime_fixture", "restart_under_stale_schema")
fn restart_under_stale_schema(host: Pid, reader: Reference) -> String

fn read_from_helper(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(read_with_link(schema_version))
}

@external(erlang, "dream_agent_runtime_fixture", "read_with_link")
fn read_with_link(version: Int) -> Int
