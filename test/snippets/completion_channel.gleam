import dream_agent/agent.{type AgentBinding, get_completion_topic}
import dream_agent/topic.{type Topic}

pub fn completion_channel(
  binding: AgentBinding(services, input, output),
) -> Topic(output) {
  get_completion_topic(binding)
}
