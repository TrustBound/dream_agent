//// Optional organization rules. Construct the adapter inside the transaction
//// for the authenticated caller. Lock membership, registrations and the
//// organization rule set until the protected operation and audit commit.

import dream_access.{
  type Actor, type AuditRecord, type Principal, type RuleFault, type RuleNames,
  type Rules, Actor, ForPerson, add_rule_entries, deserialize_rules,
  serialize_rules,
}
import dream_agent/access.{type Operation, ChangeRules}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, Current, Inactive, ManagedStore,
  run_authorized,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RuleId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{InvalidRule, RuleBindingChanged, RuleScopeMismatch}
import dream_errors.{type Error, get_cause}
import dream_uuid.{type Uuid}
import gleam/list.{try_fold}
import gleam/result.{map_error, try}

/// Trusted registrations at a specific revision. Keep the original bindings
/// available to detect a reused operation name even after a target changes.
pub type RuleCatalog {
  /// Assign a separate identity to each immutable registration snapshot.
  RuleCatalog(id: Uuid, names: RuleNames(Operation))
}

/// One saved unit. Entries retain their declaration order. Only the base
/// policy determines the mode for agents without a matching agent rule.
pub type Rule {
  /// Replace the entries for this ID together.
  Rule(id: RuleId, entries: Rules(Operation))
}

/// A row and the registrations resolved from its original catalog ID.
pub type StoredRule {
  /// Missing catalogs must fail the read. Never skip a row.
  StoredRule(
    organization: String,
    id: RuleId,
    catalog: RuleCatalog,
    body: String,
  )
}

/// The attempted edit for the authorization audit. No rule contents.
pub type RuleTarget {
  /// Create or replace these entries.
  SaveEntries(RuleId)
  /// Remove these entries.
  DeleteEntries(RuleId)
}

/// The exact validated edit for the trusted transaction.
pub type RuleChange {
  /// Store the current catalog reference with the serialized entries.
  SaveRule(id: RuleId, catalog_id: Uuid, body: String)
  /// Remove the scoped record while preserving its audit history.
  DeleteRule(id: RuleId)
}

/// Bind these callbacks to a single transaction. Resolve the current
/// subject and code policy in load_editor. Read every scoped row in stable ID
/// order. Record every verdict and apply only an authorized change.
/// Roll back on any error. Never accept store callbacks from a request.
pub type RuleStore(transaction) {
  /// Use the organization's exclusive edit lock before checking ChangeRules.
  RuleStore(
    transaction: transaction,
    load_editor: fn(transaction, Principal) ->
      Result(ManagedAuthority, Error(AgentError)),
    read: fn(transaction, Actor) -> Result(List(StoredRule), Error(AgentError)),
    record: fn(transaction, RuleTarget, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
    apply: fn(transaction, RuleChange, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
  )
}

/// Current registrations and the scoped adapter for this transaction.
pub opaque type OrganizationRules(transaction) {
  OrganizationRules(catalog: RuleCatalog, store: RuleStore(transaction))
}

type Policy {
  Policy(rules: Rules(Operation), catalog: RuleCatalog, organization: String)
}

type Edit(transaction) {
  Save(source: OrganizationRules(transaction), rule: Rule)
  Delete(source: OrganizationRules(transaction), id: RuleId)
}

/// Select the current trusted names and the storage adapter together.
///
/// ### Rebuild a current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/current_rules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedAuthority}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/rule.{
///   type RuleCatalog, type RuleStore, load_rule_authority, organization_rules,
/// }
/// import dream_errors.{type Error}
///
/// pub fn current_rules(
///   authority: ManagedAuthority,
///   store: RuleStore(transaction),
///   using catalog: RuleCatalog,
/// ) -> Result(ManagedAuthority, Error(AgentError)) {
///   let source = organization_rules(catalog, stored_in: store)
///   load_rule_authority(authority, source)
/// }
/// ```
pub fn organization_rules(
  catalog: RuleCatalog,
  stored_in store: RuleStore(transaction),
) -> OrganizationRules(transaction) {
  OrganizationRules(catalog, store)
}

/// Resolve the actor's current rules for one operation.
/// Use this in the load callback of a ManagedStore. Rebuild from the
/// original base each time and keep the lock through the protected call.
///
/// ### Rebuild a current organization policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/current_rules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedAuthority}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/rule.{
///   type RuleCatalog, type RuleStore, load_rule_authority, organization_rules,
/// }
/// import dream_errors.{type Error}
///
/// pub fn current_rules(
///   authority: ManagedAuthority,
///   store: RuleStore(transaction),
///   using catalog: RuleCatalog,
/// ) -> Result(ManagedAuthority, Error(AgentError)) {
///   let source = organization_rules(catalog, stored_in: store)
///   load_rule_authority(authority, source)
/// }
/// ```
pub fn load_rule_authority(
  authority: ManagedAuthority,
  source: OrganizationRules(transaction),
) -> Result(ManagedAuthority, Error(AgentError)) {
  let store = source.store
  case authority {
    Inactive(_, _, _, _) -> Ok(authority)
    Current(actor, organization, _, base) -> {
      use rows <- try(store.read(store.transaction, actor))
      use policy <- try(try_fold(
        rows,
        Policy(base, source.catalog, organization),
        add_registered_entries,
      ))
      Ok(Current(..authority, rules: policy.rules))
    }
  }
}

/// Authorize against the previous policy before serializing the new entries.
/// Commit audit and update together. A review leaves the rule untouched.
///
/// ### Save a scoped denial <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/save_denial.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal, deny, permission, role, rules}
/// import dream_agent/access.{Operate}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RuleId}
/// import dream_agent/rule.{type OrganizationRules, Rule, save_rule}
/// import dream_errors.{type Error}
///
/// pub fn save_denial(
///   id: RuleId,
///   source: OrganizationRules(transaction),
///   by person: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   let entries = rules() |> deny(role("editor"), to: permission(Operate))
///   save_rule(Rule(id, entries), source, by: person)
/// }
/// ```
pub fn save_rule(
  rule: Rule,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  run_edit(Save(source, rule), person)
}

/// Check current ChangeRules authority under the same lock used for deletion.
///
/// ### Remove an organization entry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/delete_denial.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RuleId}
/// import dream_agent/rule.{type OrganizationRules, delete_rule}
/// import dream_errors.{type Error}
///
/// pub fn delete_denial(
///   id: RuleId,
///   source: OrganizationRules(transaction),
///   by person: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   delete_rule(id, source, by: person)
/// }
/// ```
pub fn delete_rule(
  id: RuleId,
  source: OrganizationRules(transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  run_edit(Delete(source, id), person)
}

fn add_registered_entries(
  policy: Policy,
  row: StoredRule,
) -> Result(Policy, Error(AgentError)) {
  case row.organization == policy.organization {
    False -> Error(create_error(RuleScopeMismatch))
    True -> add_validated_entries(policy, row)
  }
}

fn add_validated_entries(
  policy: Policy,
  row: StoredRule,
) -> Result(Policy, Error(AgentError)) {
  use original <- try(
    deserialize_rules(row.body, using: row.catalog.names)
    |> map_error(rule_error_to_agent_error(_, row.id)),
  )
  use restored <- try(
    deserialize_rules(row.body, using: policy.catalog.names)
    |> map_error(rule_error_to_agent_error(_, row.id)),
  )
  case original == restored {
    False -> Error(create_error(RuleBindingChanged(row.id)))
    True ->
      Ok(
        Policy(..policy, rules: add_rule_entries(policy.rules, from: restored)),
      )
  }
}

fn rule_error_to_agent_error(
  error: Error(RuleFault),
  id: RuleId,
) -> Error(AgentError) {
  create_error(InvalidRule(id, get_cause(error)))
}

fn run_edit(
  edit: Edit(transaction),
  person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  let store = ManagedStore(edit, load_editor, save_verdict, apply_edit)
  run_authorized(ChangeRules, store, by: person)
}

fn load_editor(
  edit: Edit(transaction),
  _operation: Operation,
  person: Principal,
) -> Result(ManagedAuthority, Error(AgentError)) {
  let store = edit.source.store
  use authority <- try(store.load_editor(store.transaction, person))
  use Nil <- try(validate_editor(authority, person))
  load_rule_authority(authority, edit.source)
}

fn validate_editor(
  authority: ManagedAuthority,
  person: Principal,
) -> Result(Nil, Error(AgentError)) {
  case authority.actor, authority.organization {
    Actor(ForPerson(current), _), organization
      if current.id == person.id
      && current.organization == person.organization
      && organization == person.organization
    -> Ok(Nil)
    _, _ -> Error(create_error(RuleScopeMismatch))
  }
}

fn save_verdict(
  edit: Edit(transaction),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  let store = edit.source.store
  let target = case edit {
    Save(_, rule) -> SaveEntries(rule.id)
    Delete(_, id) -> DeleteEntries(id)
  }
  store.record(store.transaction, target, record)
}

fn apply_edit(
  edit: Edit(transaction),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  let store = edit.source.store
  use change <- try(create_change(edit))
  store.apply(store.transaction, change, record)
}

fn create_change(
  edit: Edit(transaction),
) -> Result(RuleChange, Error(AgentError)) {
  case edit {
    Delete(_, id) -> Ok(DeleteRule(id))
    Save(source, rule) -> {
      use body <- try(
        serialize_rules(rule.entries, using: source.catalog.names)
        |> map_error(rule_error_to_agent_error(_, rule.id)),
      )
      Ok(SaveRule(rule.id, source.catalog.id, body))
    }
  }
}
