import dream_agent/agent.{type Agent, add_publication, agent, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import dream_agent/topic.{type Topic}

pub fn publish_count(
  provider: Model,
  counts: Topic(Int),
) -> Agent(services, String, Int) {
  agent(name: "counter")
  |> model(provider)
  |> output(integer_schema())
  |> add_publication(to: counts)
}
