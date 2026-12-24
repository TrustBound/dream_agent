//// Use the checked edit bytes in the managed PostgreSQL round trip.

import dream_access.{
  type Actor, type AuditRecord, type Principal, type Rules, type Verdict, Action,
  Actor, Allow, Deny, ForPerson, Principal, allow, authorize_action,
  create_rule_names, permission, role, rules,
}
import dream_agent/access.{type Operation, ChangeRules, Operate}
import dream_agent/authorization.{type ManagedAuthority, Applied, Current}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId, RuleId}
import dream_agent/rule.{
  type RuleCatalog, type RuleChange, type RuleStore, type RuleTarget,
  type StoredRule, DeleteRule, RuleCatalog, RuleStore, SaveRule, StoredRule,
  organization_rules,
}
import dream_errors.{type Error}
import dream_uuid.{max, nil}
import gleam/erlang/charlist.{type Charlist, to_string}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/io.{println}
import gleam/option.{None}
import snippets/current_rules.{current_rules}
import snippets/delete_denial.{delete_denial}
import snippets/save_denial.{save_denial}

pub type Fact {
  Recorded(RuleTarget, AuditRecord(Operation))
  Changed(RuleChange, AuditRecord(Operation))
  Finished
}

pub type Transaction {
  Transaction(
    authority: ManagedAuthority,
    rows: List(StoredRule),
    events: Subject(Fact),
  )
}

pub fn editor() -> Principal {
  Principal("lee", "red", ["admin", "editor"])
}

pub fn identifier() -> RuleId {
  RuleId(nil)
}

pub fn catalog() -> RuleCatalog {
  let assert Ok(names) =
    create_rule_names(
      operations: [#("operate", Operate), #("rules", ChangeRules)],
      matchers: [#("editor", role("editor")), #("admin", role("admin"))],
    )
  RuleCatalog(max, names)
}

pub fn policy() -> Rules(Operation) {
  rules()
  |> allow(role("admin"), to: permission(ChangeRules))
  |> allow(role("editor"), to: permission(Operate))
}

pub fn current(base: Rules(Operation)) -> ManagedAuthority {
  Current(Actor(ForPerson(editor()), []), "red", None, base)
}

pub fn adapter(
  authority: ManagedAuthority,
  rows: List(StoredRule),
) -> RuleStore(Transaction) {
  RuleStore(
    Transaction(authority, rows, new_subject()),
    load_editor,
    read_entries,
    record,
    apply_change,
  )
}

pub fn decision(store: RuleStore(Transaction)) -> Verdict {
  let assert Ok(Current(actor, organization, owner, rules)) =
    current_rules(store.transaction.authority, store, using: catalog())
  authorize_action(rules, actor, Action(Operate, organization, owner))
}

pub fn main() -> Nil {
  run_operation(load_results())
}

fn load_editor(
  transaction: Transaction,
  _person: Principal,
) -> Result(ManagedAuthority, Error(AgentError)) {
  Ok(transaction.authority)
}

fn read_entries(
  transaction: Transaction,
  _actor: Actor,
) -> Result(List(StoredRule), Error(AgentError)) {
  Ok(transaction.rows)
}

fn record(
  transaction: Transaction,
  target: RuleTarget,
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  send(transaction.events, Recorded(target, record))
  Ok(Nil)
}

fn apply_change(
  transaction: Transaction,
  change: RuleChange,
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  send(transaction.events, Changed(change, record))
  Ok(Nil)
}

@external(erlang, "init", "get_plain_arguments")
fn load_results() -> List(Charlist)

fn run_operation(arguments: List(Charlist)) -> Nil {
  case arguments {
    [] -> save_entries()
    [body] -> delete_entries(body)
    _ -> panic as "Expected a save request or one committed body"
  }
}

fn save_entries() -> Nil {
  let store = adapter(current(policy()), [])
  let source = organization_rules(catalog(), stored_in: store)
  let assert Ok(Applied(Nil)) = save_denial(identifier(), source, by: editor())
  let assert Recorded(_, proof) = receive_forever(store.transaction.events)
  let assert Changed(SaveRule(id, registry, body), record) =
    receive_forever(store.transaction.events)
  let assert #(True, True, True, Allow) = #(
    id == identifier(),
    registry == catalog().id,
    record == proof,
    record.verdict,
  )
  println(body)
}

fn delete_entries(body: Charlist) -> Nil {
  let entry = StoredRule("red", identifier(), catalog(), to_string(body))
  let store = adapter(current(policy()), [entry])
  let assert Deny(_) = decision(store)
  let source = organization_rules(catalog(), stored_in: store)
  let assert Ok(Applied(Nil)) =
    delete_denial(identifier(), source, by: editor())
  let assert Recorded(_, proof) = receive_forever(store.transaction.events)
  let assert Changed(DeleteRule(id), record) =
    receive_forever(store.transaction.events)
  let assert #(True, True, Allow) = #(
    id == identifier(),
    record == proof,
    record.verdict,
  )
  println("delete")
}
