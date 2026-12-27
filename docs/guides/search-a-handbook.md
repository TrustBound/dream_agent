# Search a handbook for a group

An editor wants to share a handbook answer. Everyone who will see the answer must have access before any passage reaches the model.

From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. Use Gleam and Erlang. The [application source](https://github.com/TrustBound/dream_agent/blob/release/1.0.0/examples/agent_workshop/src/handbook.gleam) supports both modes. Run `export DREAM_AGENT_PROVIDER=mock` for the exact answers below, or [connect OpenAI or Anthropic](connect-a-model.html) for live replies.

[Try it](#try-it) · [How it works](#how-it-works)

<a id="try-it"></a>

## Try it

1. Run `gleam run -m handbook -- team leave`. Expect `Leave (§4) — Send the dates to your manager.` The editor and staff reader qualify through different roles.
2. Run `gleam run -m handbook -- visitor leave`. Expect `Stopped. Cannot share the handbook with this audience.` The visitor lacks permission, so the application cannot share the answer.
3. Run `gleam run -m handbook -- team coffee`. Expect `No matching section.` An authorized search can still return no evidence.

<a id="how-it-works"></a>

## How it works

The command selects fixture identities. In a real app, resolve every reader from trusted session data. This collection has one audience and matches exact topics. A mixed collection must apply every reader’s permissions to each row in the same store query. Keep the returned origins with the answer and check access again when the audience changes.

### Load authorized passages with their origins <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recall_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory, Search}
import dream_agent/turn.{type State, load_recalled_state, recall}
import dream_errors.{type Error}

pub fn recall_notes(
  agent: Agent(services, String, output),
  notes: Memory(services, item),
  readers: AudienceAccess,
  question: String,
  reference: String,
) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
  agent
  |> recall(notes)
  |> load_recalled_state(
    input: question,
    reference: reference,
    search: Search(question),
    for: readers,
  )
}
```

Run `gleam test` from the example directory to check your changes. [Next · Route a support ticket](route-a-ticket.html).
