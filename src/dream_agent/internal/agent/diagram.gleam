//// Draw declared edges only. Never invoke code attached to a target.
//// Node IDs depend on position, so two equal display names stay separate.

import dream_agent/internal/agent/stages.{
  type Structure, type Target, Classifier,
}
import gleam/int.{to_string}
import gleam/list.{append, flatten, fold, map, reverse}
import gleam/string.{
  concat, from_utf_codepoints, join, to_utf_codepoints, utf_codepoint_to_int,
}

type Drawing {
  Drawing(next: Int, lines: List(String), ends: List(String))
}

type Paths {
  Paths(sources: List(String), drawing: Drawing, exits: List(List(String)))
}

pub fn structure_to_mermaid(root: Structure) -> String {
  let drawing = add_agent(Drawing(0, ["flowchart TD"], []), root, " --> ")
  join(reverse(drawing.lines), "\n")
}

fn add_agent(drawing: Drawing, agent: Structure, edge: String) -> Drawing {
  let id = "n" <> to_string(drawing.next)
  let node = "  " <> id <> "[\"" <> label_to_text(agent.name) <> "\"]"
  let edges = map(reverse(drawing.ends), create_edge(_, edge, id))
  let lines = append(edges, [node, ..drawing.lines])
  let start = Drawing(drawing.next + 1, lines, [id])
  let current = fold(agent.handoffs, start, add_handoff)
  fold(agent.stages, current, add_stage)
}

fn create_edge(source: String, edge: String, target: String) -> String {
  "  " <> source <> edge <> target
}

fn add_handoff(drawing: Drawing, agent: Structure) -> Drawing {
  let branch = add_agent(drawing, agent, " -.->|handoff| ")
  Drawing(..branch, ends: drawing.ends)
}

fn add_stage(drawing: Drawing, targets: List(Target)) -> Drawing {
  case targets {
    [] -> drawing
    _ -> {
      let paths = fold(targets, Paths(drawing.ends, drawing, []), add_branch)
      Drawing(..paths.drawing, ends: flatten(reverse(paths.exits)))
    }
  }
}

fn add_branch(paths: Paths, target: Target) -> Paths {
  let branch = add_target(Drawing(..paths.drawing, ends: paths.sources), target)
  Paths(paths.sources, branch, [branch.ends, ..paths.exits])
}

fn add_target(drawing: Drawing, target: Target) -> Drawing {
  let child = add_agent(drawing, target.structure, " --> ")
  case target.routing {
    Classifier(choices, _) -> add_choices(child, choices)
    _ -> child
  }
}

fn add_choices(child: Drawing, choices: List(#(String, Target))) -> Drawing {
  let paths = fold(choices, Paths(child.ends, child, []), add_choice)
  Drawing(..paths.drawing, ends: flatten(reverse(paths.exits)))
}

fn add_choice(paths: Paths, entry: #(String, Target)) -> Paths {
  let edge = " -->|\"" <> label_to_text(entry.0) <> "\"| "
  let start = Drawing(..paths.drawing, ends: paths.sources)
  let branch = add_agent(start, entry.1.structure, edge)
  Paths(paths.sources, branch, [branch.ends, ..paths.exits])
}

// Mermaid rejects an empty quoted label. A zero-width space draws it blank.
fn label_to_text(value: String) -> String {
  case value {
    "" -> "#8203;"
    _ -> value |> to_utf_codepoints |> map(character_to_text) |> concat
  }
}

fn character_to_text(point: UtfCodepoint) -> String {
  case utf_codepoint_to_int(point) {
    n
      if n >= 65
      && n <= 90
      || n >= 97
      && n <= 122
      || n >= 48
      && n <= 57
      || n == 32
      || n == 95
      || n == 45
      || n == 46
    -> from_utf_codepoints([point])
    code -> "#" <> to_string(code) <> ";"
  }
}
