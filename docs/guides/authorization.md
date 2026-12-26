# Authorization for people and agents

[Delegation](#delegation) · [Independent agents](#independent) · [Shared reads](#shared)

Jo asks an agent to send a report. Ari reviews the proposed send. Sam receives a receipt. A fourth participant, an indexer, reads a collection under its own authority. The role names below belong to this example. Your harness supplies the authenticated identities, current roles, registered references and rules for one organization.

<a id="delegation"></a>

## Delegation

Jo acts through a particular agent. Keep the full path in the actor and resolve the agent by its stable reference. Dream Access checks Jo’s own permission first, then each link. Here Jo may send directly. Sending through the named agent requires review by a person acting directly. Sam’s right to see the receipt grants neither permission.

### Bind review to a revision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/delegated_review.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{
  type AgentRef, type Rules, add_approval, allow, ask, directly, permission,
  role, rules, through,
}
import dream_agent/access.{type Operation, ApproveAction, Dispatch}
import dream_agent/action.{type ActionRef, type ActionRevision}

pub fn build_review_rules(
  agent: AgentRef,
  action: ActionRef,
  version: ActionRevision,
) -> Rules(Operation) {
  let send = permission(Dispatch(action, version))
  let operator = role("operator")
  let reviewer = directly(role("reviewer"))
  rules()
  |> allow(operator, to: send)
  |> allow(
    through(operator, agent),
    to: send |> add_approval(ask(answered_by: reviewer)),
  )
  |> allow(reviewer, to: permission(ApproveAction(action, version)))
}
```

Evaluate the actual actor and resource with `authorize_with_audit`. For this send, `Ask` means pause. Record the evidence privately. The harness chooses how to collect an answer. At save, check the reviewer against the outstanding requirement and the exact operation under current authority. A changed revision needs a fresh check. Recheck the approved details at dispatch and enforce business preconditions at the destination.

For an ongoing delegation use `create_stand_in_actor` with a validated grant and `run_stand_in` with the store’s grant lock. Check the grant again in the transaction. A grant ID alone proves nothing.

<a id="independent"></a>

## Independent agents

The indexer acts as itself. Register it with `set_self_authority` and supply its sponsor loader. Sponsors can suspend and restore starts. The indexer needs its own permissions and its own successful start check. This rule covers only a particular collection.

### Grant a collection read to the registered indexer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/own_authority.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef, type Rules, allow, itself, permission, rules}
import dream_agent/access.{type MemoryRef, type Operation, ReadMemory}

pub fn build_index_rules(
  indexer: AgentRef,
  collection: MemoryRef,
) -> Rules(Operation) {
  rules() |> allow(itself(indexer), to: permission(ReadMemory(collection)))
}
```

The rule grants no read to Ari as a sponsor. Check the item’s audience as well. Resolve roles, sponsorship and suspension from current trusted facts before admission.

<a id="shared"></a>

## Shared reads

Use `set_readers` at submission for Sam. Keep Jo as the accountable actor. Ari needs review access separately and does not automatically receive the result. Resolve each saved reader again when opening the history, including replay after a handoff. Represent a missing identity with `None` so the read fails closed.

### Check the operator and each recipient <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/shared_readers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{
  type Actor, type AgentRef, type AudienceAccess, allow, authorize_audience,
  permission, role, rules, through,
}
import dream_agent/access.{ReadRuns}
import gleam/option.{type Option}

pub fn authorize_receipt(
  agent: AgentRef,
  by operator: Actor,
  readers people: List(Option(Actor)),
) -> AudienceAccess {
  let read = ReadRuns(agent)
  let sender = role("operator")
  rules()
  |> allow(sender, to: permission(read))
  |> allow(through(sender, agent), to: permission(read))
  |> allow(role("recipient"), to: permission(read))
  |> authorize_audience(read, by: operator, readers: people)
}
```

Pass the returned audience to `load_shared_history`. In the read adapter, translate it with `audience_to_predicate`. For `NoRows`, disclose nothing. For `RequireAll`, apply every reader’s organization, ownership requirements and audience membership in one store query. Jo and Sam can qualify through different roles. Combining their roles would lose that distinction.

A role change can hide an earlier item. Preserve permitted originals and rebuild mixed summaries only from authorized sources. Exclude derived content whose sources cannot be verified. Your application identifies recipients and controls delivery.

[Getting started](getting-started.html) · [All guides](index.html)
