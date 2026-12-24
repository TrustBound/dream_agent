//// Verify evidence for a single effective provider request before dispatch.

import dream_agent/accounting.{
  type Bounds, type Record, type TokenBounds, AwaitingReceipt, Covered, Meter,
  TokenBounds, Unreported, create_ledger, get_record, start_model,
}
import dream_agent/action.{AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{RunId}
import dream_agent/limit.{
  type Budget, CacheReadTokens, CacheWriteTokens, ConvertedCostCap,
  ConvertedCostLimit, CostCap, CostLimit, InputTokens, OutputTokens,
  ReportedSpend, Reservation, ResolvedControls, TokenCap, TokenLimit,
  TotalTokens, TreeScope, add_cap, apply_limits, create_budget, create_limits,
}
import dream_agent/money.{
  type Conversion, type Microdollars, Conversion, conversion, microdollars,
  microdollars_to_int,
}
import dream_agent/outcome.{
  type Reason, BudgetReached, ExposureUnbounded, PriceNotSet,
}
import dream_agent/provider.{
  type ModelAttempt, Model, ModelAttempt, ModelRequest,
}
import dream_agent/usage.{
  type Price, type Prices, Price, per_million, prices, set_price,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import snippets/bound_attempt.{bound_attempt}
import snippets/price_proof.{price_proof}
import snippets/rates.{rates}

pub fn tests() -> TestSuite {
  describe("Provider charge coverage", [
    it("round each token category up before adding all provider fees", fn() {
      // Act
      let actual = verified().cost(job(), rates())

      // Assert
      actual
      |> should
      |> be_equal(Some(microdollars(63)))
      |> or_fail_with(
        "Expected to round each token category up before adding all provider fees",
      )
    }),
    it("round the conversion of the combined bill once", fn() {
      // Act
      let actual = verified().converted(job(), rates(), credits())

      // Assert
      actual
      |> should
      |> be_equal(Some(7))
      |> or_fail_with(
        "Expected to round the conversion of the combined bill once",
      )
    }),
    it("admit the exact cost and converted reservations together", fn() {
      // Arrange
      let scope = TreeScope(RunId(nil))
      let terms =
        budget() |> add_cap(ConvertedCostCap(Reservation, 7, credits()))

      // Act
      let actual = admit(terms, rates(), verified())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(
            AwaitingReceipt([
              Covered(
                Meter(scope, 0, CostLimit(microdollars(63), Reservation)),
                63,
              ),
              Covered(
                Meter(scope, 1, ConvertedCostLimit(7, "credits", Reservation)),
                7,
              ),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected to admit the exact cost and converted reservations together",
      )
    }),
    it(
      "refuse monetary admission when fees push the bill beyond the budget",
      fn() {
        // Arrange
        let terms = create_budget(CostCap(Reservation, microdollars(62)))

        // Act
        let actual = admit(terms, rates(), verified())

        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            problem(BudgetReached(
              TreeScope(RunId(nil)),
              CostLimit(microdollars(62), Reservation),
            )),
          ),
        )
        |> or_fail_with(
          "Expected to refuse monetary admission when fees push the bill beyond the budget",
        )
      },
    ),
    it("refuse a converted bill that exceeds the available whole credits", fn() {
      // Arrange
      let terms = create_budget(ConvertedCostCap(Reservation, 6, credits()))

      // Act
      let actual = admit(terms, rates(), verified())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(BudgetReached(
            TreeScope(RunId(nil)),
            ConvertedCostLimit(6, "credits", Reservation),
          )),
        ),
      )
      |> or_fail_with(
        "Expected to refuse a converted bill that exceeds the available whole credits",
      )
    }),
    it("separate unknown prices from unproven quantities", fn() {
      // Act
      let actual = admit(budget(), prices("other"), verified())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(PriceNotSet("example", "demo"))))
      |> or_fail_with(
        "Expected to separate unknown prices from unproven quantities",
      )
    }),
    it("leave the underlying monetary bound absent for an unknown model", fn() {
      // Act
      let actual = verified().cost(job(), prices("other"))

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected to leave the underlying monetary bound absent for an unknown model",
      )
    }),
    it("consult the fee evidence again for a different price table", fn() {
      // Act
      let actual = admit(budget(), price_table(priced()), verified())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to consult the fee evidence again for a different price table",
      )
    }),
    it("use the exact request for each fee proof", fn() {
      // Arrange
      let attempt = job()
      let changed =
        ModelAttempt(
          ..attempt,
          request: ModelRequest(..attempt.request, reference: "other"),
        )

      // Act
      let actual = verified().cost(changed, rates())

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected to use the exact request for each fee proof")
    }),
    it(
      "price each fraction independently even when their sum is under one microdollar",
      fn() {
        // Arrange
        let proof = custom(measure(job()), Some([]))

        // Act
        let actual = proof.cost(job(), price_table(priced()))

        // Assert
        actual
        |> should
        |> be_equal(Some(microdollars(4)))
        |> or_fail_with(
          "Expected to price each fraction independently even when their sum is under one microdollar",
        )
      },
    ),
    it("accept independently proven zero quantities", fn() {
      // Arrange
      let proof =
        custom(TokenBounds(Some(0), Some(0), Some(0), Some(0)), Some([]))

      // Act
      let actual = proof.cost(job(), rates())

      // Assert
      actual
      |> should
      |> be_equal(Some(microdollars(0)))
      |> or_fail_with("Expected to accept independently proven zero quantities")
    }),
    it("retain integer precision above the exact floating point range", fn() {
      // Arrange
      let proof =
        custom(
          TokenBounds(Some(9_007_199_254_740_993), Some(0), Some(0), Some(0)),
          Some([]),
        )

      // Act
      let actual = proof.cost(job(), rates())

      // Assert
      actual
      |> should
      |> be_equal(Some(microdollars(27_021_597_764_222_979)))
      |> or_fail_with(
        "Expected to retain integer precision above the exact floating point range",
      )
    }),
    it("refuse a monetary reservation with missing evidence for input", fn() {
      // Arrange
      let proof = custom(TokenBounds(..measure(job()), input: None), Some([]))

      // Act
      let actual = admit(budget(), rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a monetary reservation with missing evidence for input",
      )
    }),
    it("detect a negative rate for input before combining categories", fn() {
      // Arrange
      let rate = Price(..priced(), input: per_million(microdollars(-1)))

      // Act
      let actual = price_proof(rate)

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected to detect a negative rate for input before combining categories",
      )
    }),
    it("refuse a monetary reservation with missing evidence for output", fn() {
      // Arrange
      let proof = custom(TokenBounds(..measure(job()), output: None), Some([]))

      // Act
      let actual = admit(budget(), rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a monetary reservation with missing evidence for output",
      )
    }),
    it("detect a negative rate for output before combining categories", fn() {
      // Arrange
      let rate = Price(..priced(), output: per_million(microdollars(-1)))

      // Act
      let actual = price_proof(rate)

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected to detect a negative rate for output before combining categories",
      )
    }),
    it(
      "refuse a monetary reservation with missing evidence for cache writes",
      fn() {
        // Arrange
        let proof =
          custom(TokenBounds(..measure(job()), cache_write: None), Some([]))

        // Act
        let actual = admit(budget(), rates(), proof)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ExposureUnbounded)))
        |> or_fail_with(
          "Expected to refuse a monetary reservation with missing evidence for cache writes",
        )
      },
    ),
    it(
      "detect a negative rate for cache writes before combining categories",
      fn() {
        // Arrange
        let rate = Price(..priced(), cache_write: per_million(microdollars(-1)))

        // Act
        let actual = price_proof(rate)

        // Assert
        actual
        |> should
        |> be_equal(False)
        |> or_fail_with(
          "Expected to detect a negative rate for cache writes before combining categories",
        )
      },
    ),
    it(
      "refuse a monetary reservation with missing evidence for cache reads",
      fn() {
        // Arrange
        let proof =
          custom(TokenBounds(..measure(job()), cache_read: None), Some([]))

        // Act
        let actual = admit(budget(), rates(), proof)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ExposureUnbounded)))
        |> or_fail_with(
          "Expected to refuse a monetary reservation with missing evidence for cache reads",
        )
      },
    ),
    it(
      "detect a negative rate for cache reads before combining categories",
      fn() {
        // Arrange
        let rate = Price(..priced(), cache_read: per_million(microdollars(-1)))

        // Act
        let actual = price_proof(rate)

        // Assert
        actual
        |> should
        |> be_equal(False)
        |> or_fail_with(
          "Expected to detect a negative rate for cache reads before combining categories",
        )
      },
    ),
    it("accept a known nonnegative price table", fn() {
      // Act
      let actual = price_proof(priced())

      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected to accept a known nonnegative price table")
    }),
    it("keep a negative rate from offsetting another category", fn() {
      // Arrange
      let proof = custom(measure(job()), Some([]))
      let rate = Price(..priced(), output: per_million(microdollars(-1)))

      // Act
      let actual = admit(budget(), price_table(rate), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to keep a negative rate from offsetting another category",
      )
    }),
    it("refuse a negative fee hidden by a larger positive one", fn() {
      // Arrange
      let proof =
        custom(measure(job()), Some([microdollars(4), microdollars(-1)]))

      // Act
      let actual = admit(budget(), rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a negative fee hidden by a larger positive one",
      )
    }),
    it("distinguish a missing fee schedule from no additional charges", fn() {
      // Arrange
      let proof = custom(measure(job()), None)

      // Act
      let actual = admit(budget(), rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to distinguish a missing fee schedule from no additional charges",
      )
    }),
    it("refuse a negative input quantity even when the total is positive", fn() {
      // Arrange
      let proof =
        custom(TokenBounds(..measure(job()), input: Some(-1)), Some([]))

      // Act
      let actual = admit(budget(), rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a negative input quantity even when the total is positive",
      )
    }),
    it("refuse a conversion whose rounding guarantee has changed", fn() {
      // Arrange
      let rate = Conversion(..credits(), version: "v2")
      let terms = create_budget(ConvertedCostCap(Reservation, 7, rate))

      // Act
      let actual = admit(terms, rates(), verified())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a conversion whose rounding guarantee has changed",
      )
    }),
    it("refuse a negative result from a certified conversion", fn() {
      // Arrange
      let rate = Conversion(..credits(), convert: fn(_) { -1 })
      let terms = create_budget(ConvertedCostCap(Reservation, 7, rate))
      let proof = bound_attempt(measure, charges, fn(_) { True })

      // Act
      let actual = admit(terms, rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse a negative result from a certified conversion",
      )
    }),
    it("keep missing fees visible in the converted unit", fn() {
      // Arrange
      let proof = custom(measure(job()), None)

      // Act
      let actual = proof.converted(job(), rates(), credits())

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected to keep missing fees visible in the converted unit",
      )
    }),
    it("keep unpriced reported exposure visible without a reservation", fn() {
      // Arrange
      let terms = create_budget(CostCap(ReportedSpend, microdollars(63)))
      let proof = custom(measure(job()), None)

      // Act
      let actual = admit(terms, rates(), proof)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(
            AwaitingReceipt([
              Unreported(Meter(
                TreeScope(RunId(nil)),
                0,
                CostLimit(microdollars(63), ReportedSpend),
              )),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected to keep unpriced reported exposure visible without a reservation",
      )
    }),
    it("bound input independently of the price table", fn() {
      // Act
      let actual = verified().tokens(job(), InputTokens)

      // Assert
      actual
      |> should
      |> be_equal(Some(4))
      |> or_fail_with(
        "Expected to bound input independently of the price table",
      )
    }),
    it("bound output independently of the price table", fn() {
      // Act
      let actual = verified().tokens(job(), OutputTokens)

      // Assert
      actual
      |> should
      |> be_equal(Some(2))
      |> or_fail_with(
        "Expected to bound output independently of the price table",
      )
    }),
    it("bound cache writes independently of the price table", fn() {
      // Act
      let actual = verified().tokens(job(), CacheWriteTokens)

      // Assert
      actual
      |> should
      |> be_equal(Some(3))
      |> or_fail_with(
        "Expected to bound cache writes independently of the price table",
      )
    }),
    it("bound cache reads independently of the price table", fn() {
      // Act
      let actual = verified().tokens(job(), CacheReadTokens)

      // Assert
      actual
      |> should
      |> be_equal(Some(7))
      |> or_fail_with(
        "Expected to bound cache reads independently of the price table",
      )
    }),
    it("bound total tokens independently of the price table", fn() {
      // Act
      let actual = verified().tokens(job(), TotalTokens)

      // Assert
      actual
      |> should
      |> be_equal(Some(16))
      |> or_fail_with(
        "Expected to bound total tokens independently of the price table",
      )
    }),
    it("preserve an independently known output ceiling without a price", fn() {
      // Arrange
      let proof = custom(TokenBounds(None, Some(2), None, None), None)
      let terms = create_budget(TokenCap(Reservation, OutputTokens, 2))

      // Act
      let actual = admit(terms, prices("none"), proof)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(
            AwaitingReceipt([
              Covered(
                Meter(
                  TreeScope(RunId(nil)),
                  0,
                  TokenLimit(OutputTokens, 2, Reservation),
                ),
                2,
              ),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected to preserve an independently known output ceiling without a price",
      )
    }),
    it("refuse an output ceiling as proof of total usage", fn() {
      // Arrange
      let proof = custom(TokenBounds(None, Some(2), None, None), None)
      let terms = create_budget(TokenCap(Reservation, TotalTokens, 2))

      // Act
      let actual = admit(terms, prices("none"), proof)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected to refuse an output ceiling as proof of total usage",
      )
    }),
    it(
      "require proven cache costs for a monetary reservation despite a known output ceiling",
      fn() {
        // Arrange
        let proof = custom(TokenBounds(None, Some(2), None, None), None)

        // Act
        let actual = admit(budget(), rates(), proof)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ExposureUnbounded)))
        |> or_fail_with(
          "Expected to require proven cache costs for a monetary reservation despite a known output ceiling",
        )
      },
    ),
  ])
}

fn job() -> ModelAttempt {
  let original = request([])
  let model = Model(..original.model, provider: "example", id: "demo")
  ModelAttempt(
    AttemptId(nil),
    ModelRequest(..original, model:, max_output_tokens: 2),
  )
}

fn measure(attempt: ModelAttempt) -> TokenBounds {
  TokenBounds(
    Some(4),
    Some(attempt.request.max_output_tokens),
    Some(3),
    Some(7),
  )
}

fn charges(
  attempt: ModelAttempt,
  catalog: Prices,
) -> Option(List(Microdollars)) {
  case #(attempt, catalog) == #(job(), rates()) {
    True -> Some([microdollars(2), microdollars(4)])
    False -> None
  }
}

fn known(rate: Conversion) -> Bool {
  rate == credits()
}

fn verified() -> Bounds {
  bound_attempt(measure, charges, known)
}

fn custom(counts: TokenBounds, fees: Option(List(Microdollars))) -> Bounds {
  bound_attempt(fn(_) { counts }, fn(_, _) { fees }, known)
}

fn credits() -> Conversion {
  conversion(unit: "credits", version: "v1", convert: round_bill)
}

fn round_bill(amount: Microdollars) -> Int {
  { microdollars_to_int(amount) + 9 } / 10
}

fn price_table(price: Price) -> Prices {
  prices(version: "revision")
  |> set_price(provider: "example", model: "demo", price:)
}

fn priced() -> Price {
  let unit = per_million(microdollars(1))
  Price(unit, unit, unit, unit)
}

fn budget() -> Budget {
  create_budget(CostCap(Reservation, microdollars(63)))
}

fn admit(
  tree: Budget,
  catalog: Prices,
  proof: Bounds,
) -> Result(Option(Record), Error(AgentError)) {
  let attempt = job()
  let controls =
    ResolvedControls(apply_limits(create_limits(), create_limits()), tree, [])
  use #(ledger, _) <- try(start_model(
    create_ledger(RunId(nil)),
    attempt,
    controls,
    catalog,
    proof,
  ))
  Ok(get_record(ledger, attempt.id))
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(RunId(nil)), None, reason))
}
