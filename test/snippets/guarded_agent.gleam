import dream_agent/agent.{type Agent, add_guardrail, agent, model}
import dream_agent/guardrail.{
  type Verdict, Pass, Trip, input_guardrail, output_guardrail,
}
import dream_agent/provider.{type Model}
import gleam/string.{contains}

pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
  agent(name: "help")
  |> model(selected)
  |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
  |> add_guardrail(output_guardrail(name: "links", check: check_reply))
}

fn check_request(text: String) -> Verdict {
  case contains(text, "api_key=") {
    True -> Trip("Remove credentials")
    False -> Pass
  }
}

fn check_reply(text: String) -> Verdict {
  case contains(text, "internal.example") {
    True -> Trip("Private link")
    False -> Pass
  }
}
