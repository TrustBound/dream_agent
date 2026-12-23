import dream_agent/action.{
  type ActionRef, type Lookup, type LookupContext, Inconclusive, Observed,
}
import dream_agent/goal.{type EvidenceRef}
import dream_agent/tool.{type Tool, type ToolFailure, set_action_status}
import gleam/dict.{type Dict, get}

pub type Receipts =
  Dict(ActionRef, EvidenceRef)

pub fn status_reader(operation: Tool(Receipts)) -> Tool(Receipts) {
  set_action_status(operation, read: read_receipt)
}

fn read_receipt(
  action: ActionRef,
  _context: LookupContext,
  receipts: Receipts,
) -> Result(Lookup, ToolFailure) {
  case get(receipts, action) {
    Ok(receipt) -> Ok(Observed([receipt]))
    Error(Nil) -> Ok(Inconclusive([]))
  }
}
