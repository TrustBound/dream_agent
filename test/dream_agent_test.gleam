//// Run every public suite with native line coverage.

import dream_agent/money_test.{tests}
import dream_test/coverage.{json_path, minimum_percent, show_missing}
import dream_test/reporters/bdd
import dream_test/runner.{exit_on_failure, results_reporters, run}

pub fn main() {
  runner.new([tests()])
  |> results_reporters([bdd.new()])
  |> runner.coverage(
    coverage.new()
    |> show_missing()
    |> minimum_percent(100.0)
    |> json_path("build/coverage/coverage.json"),
  )
  |> exit_on_failure()
  |> run()
}
