import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type Letter, type MailStore, type TeamId, save_message,
}
import dream_errors.{type Error}

pub fn team_post(
  letter: Letter,
  team: TeamId,
  store: MailStore,
) -> Result(Envelope, Error(AgentError)) {
  save_message(letter, store, team:)
}
