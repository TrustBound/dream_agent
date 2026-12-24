//// Proposals for trusted application checks. Only the harness supplies hooks.
//// Keep arguments private and resolve the tool from its managed registration.

import dream_access.{type Approval}
import dream_agent/access.{type ToolRef}
import dream_agent/tool.{type ToolCall}
import gleam/json.{type Json}

/// The exact input currently under consideration.
pub type ToolRequest {
  /// The actor and action reference stay fixed through revisions.
  ToolRequest(tool: ToolRef, call: ToolCall, arguments: Json)
}

/// A before-tool hook can narrow access. It cannot grant permission.
pub type BeforeTool {
  /// Continue with all outstanding requirements intact.
  AllowCall
  /// Supply only the new input. The harness owns the revision.
  RewriteCall(arguments: Json)
  /// Stop before later hooks or dispatch.
  DenyCall(message: String)
  /// Append a requirement to the current review.
  RequireApproval(Approval)
}
