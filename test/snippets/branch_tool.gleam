import dream_agent/subagent.{type ForkAdapter, create_fork_tool}
import dream_agent/tool.{type Tool}
import gleam/function.{identity}

pub fn branch_tool() -> Tool(ForkAdapter(transaction, journal)) {
  create_fork_tool(identity)
}
