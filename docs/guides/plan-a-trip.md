# Ask for missing trip details

A traveler wants a packing reminder. Ask for the forecast before generating text. The forecast is data and grants no permission to book travel.

From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. Use Gleam and Erlang. The [application source](https://github.com/TrustBound/dream_agent/blob/release/1.0.0/examples/agent_workshop/src/trip.gleam) supports both modes. Run `export DREAM_AGENT_PROVIDER=mock` for the exact answers below, or [connect OpenAI or Anthropic](connect-a-model.html) for live replies.

[Try it](#try-it) · [How it works](#how-it-works)

<a id="try-it"></a>

## Try it

1. Run `gleam run -m trip -- Lisbon`. Expect `What is the forecast, rain or sun?` The next plan requests a value.
2. Run `gleam run -m trip -- Lisbon rain`. Expect `Reminder — Pack a raincoat for Lisbon.` The schema maps the answer to an item for the reminder.
3. Run `gleam run -m trip -- Lisbon snow`. Expect `Stopped. Choose rain or sun.` The example has no packing rule for snow.
4. Run `gleam run -m trip -- passport=demo sun`. Expect `Stopped. Request rejected.` The guardrail catches the synthetic passport field before model dispatch.

<a id="how-it-works"></a>

## How it works

Each invocation builds a new state. A chat harness can keep the pending request and apply the answer to it later. The example checks a literal marker to show where a guardrail runs. Real personal data requires an application-specific review of what may reach the provider.

### Check the input and the answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarded_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, add_guardrail, agent, model}
import dream_agent/guardrail.{
  type Verdict, Pass, Trip, input_guardrail, output_guardrail,
}
import dream_agent/provider.{type Model}
import gleam/string.{contains}

pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
  agent(name: "help")
  |> model(selected)
  |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
  |> add_guardrail(output_guardrail(name: "links", check: check_reply))
}

fn check_request(text: String) -> Verdict {
  case contains(text, "api_key=") {
    True -> Trip("Remove credentials")
    False -> Pass
  }
}

fn check_reply(text: String) -> Verdict {
  case contains(text, "internal.example") {
    True -> Trip("Private link")
    False -> Pass
  }
}
```

Run `gleam test` from the example directory to check your changes. [Next · Look up an order with a tool](look-up-an-order.html).
