import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent, agent}
import dream_agent/application.{apply, create_application}
import dream_agent/config.{type Definition}
import dream_agent/memory_stage.{type Line, add_memory_stage}
import dream_agent/passage.{type Markdown, type Passage, split_markdown}
import gleam/list.{map}
import gleam/option.{type Option, map as map_option}
import gleam/string.{join, starts_with}

pub fn by_title(document: Markdown) -> List(Passage) {
  split_markdown(document, before: title)
}

pub fn outline(
  definition: Definition(Markdown, List(Passage)),
  reference: AgentRef,
  save: Line(services, List(Passage), List(Passage)),
) -> Option(Agent(services, Markdown, List(Passage))) {
  use operation <- map_option(create_application(
    by_title,
    definition:,
    describe: preview,
  ))
  agent(name: "outline")
  |> apply(with: operation, reference:)
  |> add_memory_stage(save)
}

fn title(line: String) -> Bool {
  starts_with(line, "# ")
}

fn preview(passages: List(Passage)) -> String {
  join(map(passages, body), "")
}

fn body(passage: Passage) -> String {
  passage.text
}
