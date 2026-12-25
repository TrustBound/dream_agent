//// Exercise the installed rules on isolated samples before publication.
//// The actual package manifest and public API remain untouched.

import dream_quality.{type Problem}
import dream_quality/sample.{add_file, create_sample, get_problems, run_rule}
import dream_standards.{dependency_levels, shared_error}
import gleam/io.{println}
import gleam/list.{any}

const package = "dream_agent"

pub fn main() -> Nil {
  let manifest = "name = \"" <> package <> "\"\n"
  let dependency = manifest <> "[dependencies]\n" <> package <> " = \"1.0.0\"\n"
  let invalid_edge = create_sample(path: "gleam.toml", source: dependency)
  let invalid_error =
    create_sample(
      path: "src/sample.gleam",
      source: "pub type Failure { Failed }\npub fn run_bad() -> Result(Nil, Failure) { Error(Failed) }\n",
    )
    |> add_file(path: "gleam.toml", source: manifest)
  let assert Ok(edges) = run_rule(invalid_edge, dependency_levels())
  let assert Ok(errors) = run_rule(invalid_error, shared_error())
  let levels =
    has_finding(get_problems(edges), "Imports.DependencyLevels", "gleam.toml")
  let shared =
    has_finding(get_problems(errors), "Api.SharedError", "src/sample.gleam")
  let assert True = levels && shared
    as "Register this package in Dream Standards before publication"
  println("Verified Dream Standards registration for " <> package)
}

fn has_finding(problems: List(Problem), rule: String, path: String) -> Bool {
  case any(problems, is_match(_, rule, path)) {
    True -> True
    False -> {
      println(rule <> " missed the invalid fixture for " <> package)
      False
    }
  }
}

fn is_match(problem: Problem, rule: String, path: String) -> Bool {
  problem.rule == rule && problem.path == path
}
