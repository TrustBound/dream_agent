# Look up an order with a tool

A customer wants a delivery update. The model can propose an order reference. Only the harness can read the customer’s records.

From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. Use Gleam and Erlang. The [application source](https://github.com/TrustBound/dream_agent/blob/release/1.0.0/examples/agent_workshop/src/order_desk.gleam) supports both modes. Run `export DREAM_AGENT_PROVIDER=mock` for the exact answers below, or [connect OpenAI or Anthropic](connect-a-model.html) for live replies.

[Try it](#try-it) · [How it works](#how-it-works)

<a id="try-it"></a>

## Try it

1. Run `gleam run -m order_desk -- B7`. Expect `In transit.` The first model response requests a lookup. The second reads the correlated result.
2. Run `gleam run -m order_desk -- R2`. Expect `Delivered.` Changing the reference selects a different record.
3. Run `gleam run -m order_desk -- Z9`. Expect `No matching order.` The scoped dictionary contains no such order. The answer makes no claim about other customers.

<a id="how-it-works"></a>

## How it works

Trace the proposal through `run_lookup`. The harness checks the tool name and verifies that `order_id` matches the request, validates the input through `run_tool` and returns the observation with the original call ID. The action reference is separate. In a service, bind the actor to the authenticated session and load only authorized rows. The local dictionary represents those rows.

### Validate input before admitting a tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/prepared_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolOutput, type ToolReply, build_call,
  run_prepared,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn prepared_tool(
  operation: Tool(services),
  admit: fn() -> Result(ToolCall, Error(AgentError)),
  services: services,
  arguments raw: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  use input <- try(build_call(operation, arguments: raw))
  use call <- try(admit())
  Ok(run_prepared(input, call, services))
}
```

Run `gleam test` from the example directory to check your changes. [Next · Review and reconcile a refund](reconcile-a-refund.html).
