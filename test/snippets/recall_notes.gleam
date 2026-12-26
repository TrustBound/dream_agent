import dream_access.{type AudienceAccess}
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory, Search}
import dream_agent/turn.{type State, load_recalled_state, recall}
import dream_errors.{type Error}

pub fn recall_notes(
  agent: Agent(services, String, output),
  notes: Memory(services, item),
  readers: AudienceAccess,
  question: String,
  reference: String,
) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
  agent
  |> recall(notes)
  |> load_recalled_state(
    input: question,
    reference: reference,
    search: Search(question),
    for: readers,
  )
}
