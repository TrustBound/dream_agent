import dream_agent/agent.{type Agent, agent, instructions, model}
import dream_agent/provider.{Model, ModelOptions}

pub fn assistant() -> Agent(Nil, String, String) {
  agent(name: "translator")
  |> model(Model("example", "small", ModelOptions([])))
  |> instructions("Translate the given sentence.")
}
