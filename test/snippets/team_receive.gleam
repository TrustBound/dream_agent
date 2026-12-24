import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Envelope, type MailDelivery, type MailStore, save_delivery,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_receive(
  mail: Envelope,
  store: MailStore,
) -> Result(Option(MailDelivery), Error(AgentError)) {
  save_delivery(mail, store)
}
