# Route a support ticket

A customer asks where a parcel is. A classifier selects a queue and the harness passes the original request to a specialist.

From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. Use Gleam and Erlang. The [application source](https://github.com/TrustBound/dream_agent/blob/release/1.0.0/examples/agent_workshop/src/inbox.gleam) supports both modes. Run `export DREAM_AGENT_PROVIDER=mock` for the exact answers below, or [connect OpenAI or Anthropic](connect-a-model.html) for live replies.

[Try it](#try-it) · [How it works](#how-it-works)

<a id="try-it"></a>

## Try it

1. Run `gleam run -m inbox -- "Where is my parcel?"`. Expect `delivery — Which order should I track?` The delivery agent asks for the missing reference.
2. Run `gleam run -m inbox -- "Receipt please"`. Expect `accounts — Open Billing and select Download receipt.` The typed choice selects the accounts agent.
3. Run `gleam run -m inbox -- "Parcel receipt"`. Expect `front desk — What can I help you with?` Both keywords match. The local classifier asks for clarification.

<a id="how-it-works"></a>

## How it works

The mock classifier uses keywords to make its responses predictable. The output schema is the important part. A response of `{"queue":"admin"}` fails validation before the harness can select a specialist. Try changing the reply in `local_classifier` and run the tests. The queues belong to this application.

The same `output` step can require a number instead of a queue. Compare the two schemas when adapting the classifier.

### Require an integer response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/calculator.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent, agent, input, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import gleam/int.{to_string}

pub fn calculator(selected: Model) -> Agent(Nil, Int, Int) {
  agent(name: "double")
  |> model(selected)
  |> input(describe_number)
  |> output(integer_schema())
}

fn describe_number(number: Int) -> String {
  "Double " <> to_string(number)
}
```

Run `gleam test` from the example directory to check your changes. [Next · Ask for missing trip details](plan-a-trip.html).
