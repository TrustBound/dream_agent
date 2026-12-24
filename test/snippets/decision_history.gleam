import dream_access.{type Principal}
import dream_agent/audit.{type AuditRecord, type AuditStore, load_audit_records}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_errors.{type Error}

pub fn inspect_decision(
  id: DecisionId,
  store: AuditStore(connection, detail),
  reader: Principal,
) -> Result(List(AuditRecord(detail)), Error(AgentError)) {
  load_audit_records(id, store, by: reader)
}
