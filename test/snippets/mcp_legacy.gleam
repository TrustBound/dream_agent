import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Discovery, type Elicitation, type LegacyAnswer, type Outbound,
  type Pending, type Session, is_request, save_legacy_answer,
  start_initialization,
}
import dream_errors.{type Error}

pub fn initialize_peer(session: Session, client: Discovery) -> Pending {
  start_initialization(session, client)
}

pub fn answer_peer(
  request: Elicitation,
  answer: LegacyAnswer,
) -> Result(Nil, Error(AgentError)) {
  save_legacy_answer(request, answer)
}

pub fn expects_reply(message: Outbound) -> Bool {
  is_request(message)
}
