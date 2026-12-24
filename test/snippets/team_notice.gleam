import dream_agent/error.{type AgentError}
import dream_agent/message.{type UserPart}
import dream_agent/team.{type MailDelivery, type MailStore, load_notice}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_notice(
  receipt: MailDelivery,
  store: MailStore,
) -> Result(Option(UserPart), Error(AgentError)) {
  load_notice(receipt, store)
}
