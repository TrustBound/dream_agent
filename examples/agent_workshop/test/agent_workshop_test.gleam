import connection_test
import dream_test/reporters/bdd
import dream_test/runner.{exit_on_failure, results_reporters, run}
import handbook_test
import inbox_test
import order_desk_test
import refund_test
import trip_test
import workshop_test

pub fn main() {
  runner.new([
    inbox_test.tests(),
    connection_test.tests(),
    trip_test.tests(),
    order_desk_test.tests(),
    handbook_test.tests(),
    refund_test.tests(),
    workshop_test.tests(),
  ])
  |> results_reporters([bdd.new()])
  |> exit_on_failure()
  |> run()
}
