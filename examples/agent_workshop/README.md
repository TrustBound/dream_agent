# Run a Dream Agent application

Each application is a separate Gleam entry point. They share a manifest and a [model harness](src/workshop.gleam). The dependency on Dream Agent points to the checkout two directories above. Keep the project there.

Use Gleam 1.19.2 and Erlang/OTP 28 to reproduce the development environment. From the repository root, run `cd examples/agent_workshop` and then `gleam deps download`. The first download needs access to Hex and GitHub. Run `export DREAM_AGENT_PROVIDER=mock` for local replies without an account. All five apps also support live models. No payment system or PostgreSQL server is involved.

## Choose a provider

Follow [Connect a model](../../docs/guides/connect-a-model.md) for the full settings. Set `DREAM_AGENT_PROVIDER` to `openai` or `anthropic` and inject only the corresponding `OPENAI_API_KEY` or `ANTHROPIC_API_KEY`. Set `DREAM_AGENT_MODEL` and `DREAM_AGENT_EFFORT` for that model. Supply positive integers for `DREAM_AGENT_MAX_OUTPUT_TOKENS` per call, `DREAM_AGENT_CONNECT_TIMEOUT_MS` and `DREAM_AGENT_REQUEST_TIMEOUT_MS`. Live calls send inputs to that provider and can incur charges. Use synthetic data.

| What you want to do | Run from this directory | Follow the code |
| --- | --- | --- |
| Route a support ticket | `gleam run -m inbox -- "Where is my parcel?"` | [App](src/inbox.gleam) · [Guide](../../docs/guides/route-a-ticket.md) |
| Ask for missing information | `gleam run -m trip -- Lisbon rain` | [App](src/trip.gleam) · [Guide](../../docs/guides/plan-a-trip.md) |
| Look up an order with a tool | `gleam run -m order_desk -- B7` | [App](src/order_desk.gleam) · [Guide](../../docs/guides/look-up-an-order.md) |
| Search for a shared answer | `gleam run -m handbook -- team leave` | [App](src/handbook.gleam) · [Guide](../../docs/guides/search-a-handbook.md) |
| Reconcile a refund | `gleam run -m refund -- failed-email` | [App](src/refund.gleam) · [Guide](../../docs/guides/reconcile-a-refund.md) |

## Follow a turn

Start with `inbox`. The harness reads the next plan and gives the planned model work to the selected backend. Dream Agent checks the response against the original request. The resulting queue determines which specialist gets the ticket.

Next, open `order_desk`. The first reply proposes a tool. The application chooses the permitted handler and supplies the customer's records. Dream Agent pairs the result with its request. Only then can the second model step explain the status.

[Connection](src/connection.gleam) uses Dream Config and Dream HTTP Client with Dream Agent’s request encoders and stream readers. Live errors stop the command. These examples run in one process and do not persist state between commands.

## Check your changes

Run `gleam test` here for the [behavior tests](test/agent_workshop_test.gleam). From the repository root, `make check-examples` also checks formatting, strict compilation and the output of the five commands above.
