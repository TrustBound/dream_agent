# Connect a model to the workshop

Run the same application with a local script, OpenAI Responses or Anthropic Messages. The harness selects the provider once when each command starts. Live calls can cost money and send example data to the selected provider. Use synthetic inputs.

[Try it](#try-it) · [Settings](#settings) · [Follow a request](#follow-a-request)

<a id="try-it"></a>

## Try it

1. From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. The workshop uses the local Dream Agent checkout.
2. Run `DREAM_AGENT_PROVIDER=mock gleam run -m order_desk -- B7`. Expect `In transit.` This path needs no account.
3. Supply the live settings below in your shell. Inject the selected key through your secret manager. Keep it out of source, command arguments and shell history.
4. Run `DREAM_AGENT_PROVIDER=openai gleam run -m order_desk -- B7` or `DREAM_AGENT_PROVIDER=anthropic gleam run -m order_desk -- B7`. Use a model and effort supported by that provider. Expect a lookup followed by an answer about the shipment. Wording can vary. Look for token usage on standard error for each completed exchange.
5. Try [routing a ticket](route-a-ticket.html) with the same settings. Use `export DREAM_AGENT_PROVIDER=mock` to reproduce the exact answers in the guides.

<a id="settings"></a>

## Settings

Dream Config reads environment variables. Set the provider explicitly for every shell or prefix each command as above. Mock mode reads only the provider. Both live providers require all shared settings and their own key.

| Variable | Supply |
| --- | --- |
| `DREAM_AGENT_PROVIDER` | `openai`, `anthropic` or `mock` |
| `DREAM_AGENT_MODEL` | A model ID available to your account that supports the selected effort, streaming, tool calls and structured output |
| `DREAM_AGENT_EFFORT` | `low`, `medium`, `high` or `max`, subject to model support |
| `DREAM_AGENT_MAX_OUTPUT_TOKENS` | A positive integer applied separately to every model call. A two-call run can consume that allowance twice. |
| `DREAM_AGENT_CONNECT_TIMEOUT_MS` | Positive whole milliseconds to establish a connection |
| `DREAM_AGENT_REQUEST_TIMEOUT_MS` | Positive whole milliseconds for the request |
| `OPENAI_API_KEY` | Only for OpenAI |
| `ANTHROPIC_API_KEY` | Only for Anthropic |

<a id="follow-a-request"></a>

## Follow a request

The [workshop](https://github.com/TrustBound/dream_agent/tree/release/1.0.0/examples/agent_workshop) passes the planned work to Dream Agent’s provider adapters. Dream HTTP Client posts to the selected HTTPS endpoint with redirects disabled. The CLI buffers the event stream and displays the checked result. A missing setting, failed request or unusable reply stops the command without switching to a fixture. Check model capabilities and the reported status if a provider rejects a request.

| App | What reaches the model | What stays in the harness |
| --- | --- | --- |
| [Inbox](route-a-ticket.html) | The ticket goes to a classifier and then a specialist | Validate the queue and choose the specialist |
| [Trip](plan-a-trip.html) | Packing details after a valid forecast and input check | Ask for missing information and reject the sample passport field |
| [Order desk](look-up-an-order.html) | The requested order ID, then the matching tool result | Reject a different ID and look up the synthetic order locally |
| [Handbook](search-a-handbook.html) | The topic and a permitted matching passage | Check every reader before dispatch |
| [Refund](reconcile-a-refund.html) | A synthetic request to extract an order and amount | Check B7 and 500 cents, simulate approval, inspect the ledger and assess the goal. No payment or email is sent. |

Run `gleam test` in the workshop to exercise both protocols with synthetic responses. Tests never require provider credentials.
