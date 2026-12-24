import dream_agent/agent.{type Agent, validate_content}
import dream_agent/error.{type AgentError}
import dream_agent/guardrail.{InputText}
import dream_errors.{type Error}

pub fn check_rewrite(
  agent: Agent(services, input, output),
  text: String,
) -> Result(Nil, Error(AgentError)) {
  validate_content(agent, InputText(text))
}
