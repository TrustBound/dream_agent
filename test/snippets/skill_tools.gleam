import dream_agent/access.{type ToolBinding, type ToolRef, get_skill_tools}
import gleam/set.{from_list}

pub fn skill_tools(
  offered: List(ToolBinding(services)),
  resolved: List(ToolRef),
) -> List(ToolBinding(services)) {
  get_skill_tools(offered, allowed: from_list(resolved))
}
