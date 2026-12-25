# Event-driven agents

[Publish](#publish) · [Subscribe](#subscribe) · [Route](#route) · [Recover](#recover)

The invoices service sends an alert when an incident opens and another when it closes. The subscriber needs both events in one conversation. A repeated notification must never create a second run for the same delivery.

<a id="publish"></a>

## Publish

Use the event ID as the duplicate key and the service as the conversation subject. The example uses `opened` and `closed` as distinct IDs for a single incident. Use stable, distinct event IDs across incidents in your application.

### Route a structured event by its fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/alert_topic.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/identity.{DefinitionVersion}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/topic.{
  type Topic, set_message_key, set_message_subject, topic,
}
import gleam/json.{type Json, object, string}

pub type Alert {
  Alert(id: String, service: String)
}

pub fn alert_topic() -> Topic(Alert) {
  let schema = {
    use id <- field("id", string_schema(), "Event identifier")
    use service <- field("service", string_schema(), "Affected service")
    build_schema(Alert(id, service))
  }
  topic(
    name: "alert.fired",
    version: DefinitionVersion("v1"),
    schema:,
    to_json: alert_to_json,
  )
  |> set_message_key(get_alert_id)
  |> set_message_subject(get_alert_subject)
}

fn alert_to_json(alert: Alert) -> Json {
  object([#("id", string(alert.id)), #("service", string(alert.service))])
}

fn get_alert_id(alert: Alert) -> String {
  alert.id
}

fn get_alert_subject(alert: Alert) -> String {
  "service/" <> alert.service
}
```

Pass a trusted writer, authenticated actor and explicit window policy to `submit_event`. The writer authorizes the operation and commits the publication, deliveries and wake-ups together. On duplicate reuse the returned ID identifies the earlier message. On a budget refusal commit the reason and report the refusal without dispatching any delivery.

### Publish with a fixed or sliding window <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/windowed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type PublicationWriter, type WindowMode, create_publisher, save_publication,
}
import dream_agent/topic.{type MessageId, type Topic}
import dream_errors.{type Error}
import gleam/result.{try}
import gleam/time/duration.{type Duration}

pub fn submit_event(
  value: value,
  channel: Topic(value),
  writer: PublicationWriter(connection),
  actor: Principal,
  policy: WindowMode,
  window: Duration,
) -> Result(MessageId, Error(AgentError)) {
  use publisher <- try(create_publisher(writer, mode: policy, duration: window))
  save_publication(value, publisher, by: actor, to: channel)
}
```

<a id="subscribe"></a>

## Subscribe

Call `listen` on the binding before registration. Register the result and validate the registry. From a committed message, resolve its current recipients and check permission for each target. The name and codec version identify the contract. Preparing input resolves the registered definition and validates the data. An authorized dispatch still requires its own transaction.

### Prepare input for a registered subscriber <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type AgentBinding, add_subscription}
import dream_agent/config.{
  type Pin, type Registry, type StoredInput, find_subscribers,
  serialize_delivery,
}
import dream_agent/error.{type AgentError}
import dream_agent/topic.{type Publication, type Topic, NamedSource}
import dream_errors.{type Error}

pub fn listen(
  binding: AgentBinding(services, input, output),
  channel: Topic(input),
) -> AgentBinding(services, input, output) {
  add_subscription(binding, to: channel)
}

pub fn recipients(
  message: Publication,
  registry: Registry(services),
) -> List(Pin) {
  find_subscribers(NamedSource(message.name, message.version), registry)
}

pub fn prepare_delivery(
  message: Publication,
  pin: Pin,
  registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  serialize_delivery(message, to: pin, using: registry)
}
```

<a id="route"></a>

## Route

Use `deliver_alert` to check how the codec preserves routing facts. The topic test round-trips both alerts. The expected results are below.

| Alert ID | Key | Subject |
| --- | --- | --- |
| `opened` | `opened` | `service/invoices` |
| `closed` | `closed` | `service/invoices` |

### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/topic.{
  type Message, type MessageId, type Topic, Completion, Named, build_message,
  deserialize_publication, get_source, serialize_publication,
}
import dream_errors.{type Error}
import gleam/option.{type Option, None, Some}

pub fn deliver_alert(
  channel: Topic(value),
  body: value,
  id: MessageId,
) -> Option(Result(Message(value), Error(AgentError))) {
  case get_source(channel) {
    Named(codec) -> {
      let message = build_message(channel, body, id:)
      let stored = serialize_publication(message, using: codec)
      Some(deserialize_publication(stored, using: codec))
    }
    Completion(_) -> None
  }
}
```

The harness resolves the organization, subscriber and subject to one session. An alert for a different service selects a different session. A message without a subject starts a fresh session. With managed PostgreSQL, use `agent_resolve_delivery_session` and preserve the original source item through redelivery. Persist the selected ordering on creation and retain it during handoff.

<a id="recover"></a>

## Recover

Use the committed delivery ID to recover its original run binding. Recheck authority, capacity and the current tree generation. A server taking over a committed claim uses `agent_resume_delivery` after it claims that same work. A lost acknowledgement requires reading the committed state before another dispatch.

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

Pass an authorized snapshot to `recover_journal`. The cancellation fixture returns `StayClosed` even when the crash threshold has been reached. A pending operation needs reconciliation against its durable receipt before any further action. Use message and delivery IDs for correlation and keep alert bodies out of traces.

Run `make check` for the snippet comparisons, typed tests and PostgreSQL contention and recovery fixtures.
