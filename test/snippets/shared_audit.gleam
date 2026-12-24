import dream_access.{type AudienceAccess, type Principal}
import dream_agent/audit.{type AuditRecord}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/identity.{type DecisionId}
import dream_agent/sharing.{type SharedAuditStore, load_shared_audit_records}
import dream_errors.{type Error}

pub fn shared_audit(
  run: Run,
  store: SharedAuditStore(connection, detail),
  decision decision: DecisionId,
  by person: Principal,
  for audience: AudienceAccess,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  load_shared_audit_records(run, store, decision:, by: person, for: audience)
}
