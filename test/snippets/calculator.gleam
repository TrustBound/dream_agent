import dream_agent/agent.{type Agent, agent, input, model, output}
import dream_agent/provider.{type Model}
import dream_agent/schema.{integer_schema}
import gleam/int.{to_string}

pub fn calculator(selected: Model) -> Agent(Nil, Int, Int) {
  agent(name: "double")
  |> model(selected)
  |> input(describe_number)
  |> output(integer_schema())
}

fn describe_number(number: Int) -> String {
  "Double " <> to_string(number)
}
