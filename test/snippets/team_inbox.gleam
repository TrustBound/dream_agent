import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type MailStore, type TeamId, load_messages,
}
import dream_errors.{type Error}

pub fn team_inbox(
  team: TeamId,
  store: MailStore,
) -> Result(List(Envelope), Error(AgentError)) {
  load_messages(team, store)
}
