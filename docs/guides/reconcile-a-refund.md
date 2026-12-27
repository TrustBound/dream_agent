# Review and reconcile a refund

A reviewer saw a five-dollar refund for order B7. The recovery worker must determine what happened after an acknowledgement went missing. It has no ability to issue another refund.

From the repository root, run `cd examples/agent_workshop` and `gleam deps download`. Use Gleam and Erlang. The [application source](https://github.com/TrustBound/dream_agent/blob/release/1.0.0/examples/agent_workshop/src/refund.gleam) supports both modes. Run `export DREAM_AGENT_PROVIDER=mock` for the exact answers below, or [connect OpenAI or Anthropic](connect-a-model.html) for live replies.

[Try it](#try-it) · [How it works](#how-it-works)

<a id="try-it"></a>

## Try it

1. Run `gleam run -m refund -- revised`. Expect `Stopped. The refund changed. Request a fresh review.` The amount changed to seven dollars. The saved view has a different revision.
2. Run `gleam run -m refund -- unknown`. Expect `Unknown — check the payment record before acting.` The lookup found no conclusive evidence. The email is still unassessed.
3. Run `gleam run -m refund -- failed-email`. Expect `Partially achieved — refund confirmed, email failed.` The payment receipt satisfies one requirement. The notification is still outstanding.
4. Run `gleam run -m refund -- confirmed`. Expect `Achieved — refund and email confirmed.` Both requirements have evidence.

<a id="how-it-works"></a>

## How it works

The model extracts `order_id` and `amount_cents` from a sample request. The harness requires B7 and 500 cents before review. A model reply cannot approve a refund. A local snapshot stands in for the approval transaction and a list stands in for the destination ledger. Each command is an independent replay. A durable service must keep the original action reference across attempts, recheck authority and revision atomically, and independently authorize the status read. A missing receipt alone cannot justify a second write.

### Save an approval against the reviewed snapshot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/approval.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type Principal}
import dream_agent/decision.{
  type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
  save_approval, set_standing_rule_scope,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn approve_run(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed)
  |> set_standing_rule_scope(ThisRun)
  |> save_approval(runtime, by: lead)
}

pub fn approve_once(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed) |> save_approval(runtime, by: lead)
}
```

Run `gleam test` from the example directory to check your changes. [Next · Search a handbook for a group](search-a-handbook.html).
