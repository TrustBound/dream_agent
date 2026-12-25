//// Resolution is a pure operation. The caller values in these fixtures
//// exercise precedence and carry no application spending policy.

import checked_capacity.{capacity, depth}
import dream_agent/config.{
  create_config, create_controls, require_controls, set_budget, set_defaults,
  set_limits, validate_config,
}
import dream_agent/error.{AgentError}
import dream_agent/failure.{InvalidAgentCapacity, InvalidTreeDepth}
import dream_agent/limit.{
  CacheReadTokens, CacheWriteTokens, ConvertedCostCap, CostCap, CountExecuting,
  CountUnfinished, HelperBudget, InputTokens, OrganizationBudget, OutputTokens,
  ReportedSpend, RequestCap, Reservation, ResolvedControls, Shape, TokenCap,
  ToolUseCap, TotalTokens, add_cap, apply_limits, create_budget, create_limits,
  get_caps, set_agent_counting, set_max_concurrent_agents, set_max_depth,
  set_max_turns,
}
import dream_agent/money.{conversion, dollars, microdollars_to_int}
import dream_agent/outcome.{BudgetNotSet, ConfigInvalid}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/option.{None}
import snippets/agent_capacity.{get_slots}
import snippets/agent_counting.{agent_counting}
import snippets/managed_controls.{managed_controls}
import snippets/run_budget.{run_budget}
import snippets/run_shape.{run_shape}
import snippets/tree_depth.{lead_only, stored_depth}

pub fn tests() -> TestSuite {
  describe("Run controls", [
    it("refuse zero enabled depth before resolving limits", fn() {
      // Act
      let actual = run_shape(depth: 0, agents: 1, turns: 20)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Maximum depth must be positive",
          AgentError(None, None, ConfigInvalid(InvalidTreeDepth(0))),
        )),
      )
      |> or_fail_with("Expected an explicit positive depth")
    }),
    it("refuse negative enabled depth before resolving limits", fn() {
      // Act
      let actual = run_shape(depth: -1, agents: 1, turns: 20)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Maximum depth must be positive",
          AgentError(None, None, ConfigInvalid(InvalidTreeDepth(-1))),
        )),
      )
      |> or_fail_with("Expected an explicit positive depth")
    }),
    it("inherit root only and allow an explicit positive override", fn() {
      // Arrange
      let defaults = lead_only(create_limits())
      // Act
      let inherited = apply_limits(create_limits(), defaults)
      let changed =
        apply_limits(set_max_depth(create_limits(), depth(2)), defaults)
      // Assert
      #(stored_depth(inherited), stored_depth(changed))
      |> should
      |> be_equal(#(0, 2))
      |> or_fail_with("Expected zero only for the stored lead-only policy")
    }),
    it("refuse zero tree capacity before resolving limits", fn() {
      // Act
      let actual = run_shape(depth: 2, agents: 0, turns: 20)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Tree capacity must be positive",
          AgentError(None, None, ConfigInvalid(InvalidAgentCapacity(0))),
        )),
      )
      |> or_fail_with("The lead must be able to resume")
    }),
    it("refuse negative tree capacity before resolving limits", fn() {
      // Act
      let actual = run_shape(depth: 2, agents: -1, turns: 20)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Tree capacity must be positive",
          AgentError(None, None, ConfigInvalid(InvalidAgentCapacity(-1))),
        )),
      )
      |> or_fail_with("The lead must be able to resume")
    }),
    it("preserve a single checked slot at the storage boundary", fn() {
      // Arrange
      let assert Ok(shape) = run_shape(depth: 2, agents: 1, turns: 20)
      // Act
      let actual = get_slots(shape)
      // Assert
      actual
      |> should
      |> be_equal(1)
      |> or_fail_with("Keep the exact requested capacity")
    }),
    it("inherit execution counting independently of the run capacity", fn() {
      // Arrange
      let defaults = create_limits() |> set_agent_counting(CountExecuting)
      let run = create_limits() |> set_max_concurrent_agents(capacity(10))

      // Act
      let actual = apply_limits(run, defaults)

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(3), capacity(10), 50, CountExecuting))
      |> or_fail_with(
        "A capacity change must preserve the application counting policy",
      )
    }),
    it(
      "restore unfinished counting without changing the inherited capacity",
      fn() {
        // Arrange
        let defaults =
          create_limits()
          |> set_agent_counting(CountExecuting)
          |> set_max_concurrent_agents(capacity(10))

        // Act
        let actual = agent_counting(create_limits(), defaults, CountUnfinished)

        // Assert
        actual
        |> should
        |> be_equal(Shape(depth(3), capacity(10), 50, CountUnfinished))
        |> or_fail_with(
          "A run can override only how the tree counts its members",
        )
      },
    ),
    it("select executing agents for a tree with ordinary shape defaults", fn() {
      // Act
      let actual =
        agent_counting(create_limits(), create_limits(), CountExecuting)

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(3), capacity(20), 50, CountExecuting))
      |> or_fail_with(
        "Changing membership does not change the numeric defaults",
      )
    }),
    it("use the shipped shape only where both selections omit a value", fn() {
      // Act
      let actual = apply_limits(create_limits(), create_limits())

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(3), capacity(20), 50, CountUnfinished))
      |> or_fail_with(
        "Expected the operation to use the shipped shape only where both selections omit a value",
      )
    }),
    it("combine per-run turns with application depth and concurrency", fn() {
      // Act
      let assert Ok(actual) = run_shape(depth: 2, agents: 10, turns: 20)

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(2), capacity(10), 20, CountUnfinished))
      |> or_fail_with(
        "Expected the operation to combine per-run turns with application depth and concurrency",
      )
    }),
    it(
      "resolve depth at the run while keeping application turns and shipped concurrency",
      fn() {
        // Arrange
        let defaults =
          create_limits() |> set_max_depth(depth(2)) |> set_max_turns(20)

        // Act
        let actual =
          apply_limits(create_limits() |> set_max_depth(depth(3)), defaults)

        // Assert
        actual
        |> should
        |> be_equal(Shape(depth(3), capacity(20), 20, CountUnfinished))
        |> or_fail_with(
          "Expected the operation to resolve depth at the run while keeping application turns and shipped concurrency",
        )
      },
    ),
    it("keep application depth while changing only concurrency", fn() {
      // Arrange
      let defaults =
        create_limits()
        |> set_max_depth(depth(2))
        |> set_max_concurrent_agents(capacity(10))

      // Act
      let actual =
        apply_limits(
          create_limits() |> set_max_concurrent_agents(capacity(20)),
          defaults,
        )

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(2), capacity(20), 50, CountUnfinished))
      |> or_fail_with(
        "Expected the operation to keep application depth while changing only concurrency",
      )
    }),
    it("override all application fields independently", fn() {
      // Arrange
      let defaults =
        create_limits()
        |> set_max_depth(depth(2))
        |> set_max_concurrent_agents(capacity(10))
        |> set_max_turns(20)
      let run =
        create_limits()
        |> set_max_depth(depth(3))
        |> set_max_concurrent_agents(capacity(20))
        |> set_max_turns(50)

      // Act
      let actual = apply_limits(run, defaults)

      // Assert
      actual
      |> should
      |> be_equal(Shape(depth(3), capacity(20), 50, CountUnfinished))
      |> or_fail_with(
        "Expected the operation to override all application fields independently",
      )
    }),
    it(
      "keep every token category and request and tool constraints in declaration order",
      fn() {
        // Arrange
        let budget =
          create_budget(TokenCap(ReportedSpend, InputTokens, 200_000))
          |> add_cap(TokenCap(Reservation, OutputTokens, 200_000))
          |> add_cap(TokenCap(Reservation, TotalTokens, 2_000_000))
          |> add_cap(TokenCap(Reservation, CacheReadTokens, 200_000))
          |> add_cap(TokenCap(ReportedSpend, CacheWriteTokens, 200_000))
          |> add_cap(RequestCap(200))
          |> add_cap(ToolUseCap(500))

        // Act
        let actual = get_caps(budget)

        // Assert
        actual
        |> should
        |> be_equal([
          TokenCap(ReportedSpend, InputTokens, 200_000),
          TokenCap(Reservation, OutputTokens, 200_000),
          TokenCap(Reservation, TotalTokens, 2_000_000),
          TokenCap(Reservation, CacheReadTokens, 200_000),
          TokenCap(ReportedSpend, CacheWriteTokens, 200_000),
          RequestCap(200),
          ToolUseCap(500),
        ])
        |> or_fail_with(
          "Expected the operation to keep every token category and request and tool constraints in declaration order",
        )
      },
    ),
    it("preserve reported spend separately from a converted reservation", fn() {
      // Arrange
      let rate =
        conversion(
          unit: "points",
          version: "first",
          convert: microdollars_to_int,
        )

      // Act
      let actual =
        run_budget(
          dollars(5),
          mode: ReportedSpend,
          converted: 500,
          conversion: rate,
          converted_mode: Reservation,
        )

      // Assert
      actual
      |> should
      |> be_equal([
        CostCap(ReportedSpend, dollars(5)),
        ConvertedCostCap(Reservation, 500, rate),
      ])
      |> or_fail_with(
        "Expected the operation to preserve reported spend separately from a converted reservation",
      )
    }),
    it(
      "preserve direct reservation separately from converted reported spend",
      fn() {
        // Arrange
        let rate =
          conversion(
            unit: "points",
            version: "second",
            convert: microdollars_to_int,
          )

        // Act
        let actual =
          run_budget(
            dollars(5),
            mode: Reservation,
            converted: 500,
            conversion: rate,
            converted_mode: ReportedSpend,
          )

        // Assert
        actual
        |> should
        |> be_equal([
          CostCap(Reservation, dollars(5)),
          ConvertedCostCap(ReportedSpend, 500, rate),
        ])
        |> or_fail_with(
          "Expected the operation to preserve direct reservation separately from converted reported spend",
        )
      },
    ),
    it("return budget not set for a shape alone", fn() {
      // Arrange
      let assert Ok(registry) = validate_config(create_config())
      let run =
        create_controls()
        |> set_limits(create_limits() |> set_max_depth(depth(2)))

      // Act
      let actual = require_controls(run, registry, inherited: [])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid("Budget not set", AgentError(None, None, BudgetNotSet))),
      )
      |> or_fail_with(
        "Expected the operation to return budget not set for a shape alone",
      )
    }),
    it("refuse to treat an organization budget as a tree budget", fn() {
      // Arrange
      let assert Ok(registry) = validate_config(create_config())
      let organization = create_budget(ToolUseCap(500))

      // Act
      let actual =
        require_controls(create_controls(), registry, inherited: [
          OrganizationBudget(nil, organization),
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid("Budget not set", AgentError(None, None, BudgetNotSet))),
      )
      |> or_fail_with(
        "Expected the operation to refuse to treat an organization budget as a tree budget",
      )
    }),
    it("accept an explicit tree budget without application settings", fn() {
      // Arrange
      let tree = create_budget(RequestCap(200))
      let assert Ok(registry) = validate_config(create_config())
      let run = create_controls() |> set_budget(tree)

      // Act
      let actual = require_controls(run, registry, inherited: [])

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          ResolvedControls(
            Shape(depth(3), capacity(20), 50, CountUnfinished),
            tree,
            [],
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to accept an explicit tree budget without application settings",
      )
    }),
    it("inherit the application budget when overriding only the shape", fn() {
      // Arrange
      let tree = create_budget(RequestCap(200))

      // Act
      let actual =
        managed_controls(
          tree,
          defaults: create_limits() |> set_max_depth(depth(2)),
          overrides: create_limits() |> set_max_turns(20),
          inherited: [],
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          ResolvedControls(
            Shape(depth(2), capacity(20), 20, CountUnfinished),
            tree,
            [],
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to inherit the application budget when overriding only the shape",
      )
    }),
    it(
      "keep independent helper and organization budgets with the application tree",
      fn() {
        // Arrange
        let tree = create_budget(CostCap(ReportedSpend, dollars(5)))
        let organization = create_budget(CostCap(Reservation, dollars(5)))
        let child = create_budget(RequestCap(200))
        let inherited = [
          OrganizationBudget(nil, organization),
          HelperBudget(max, child),
        ]

        // Act
        let actual =
          managed_controls(
            tree,
            defaults: create_limits(),
            overrides: create_limits(),
            inherited:,
          )

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ResolvedControls(
              Shape(depth(3), capacity(20), 50, CountUnfinished),
              tree,
              [
                OrganizationBudget(nil, organization),
                HelperBudget(max, child),
              ],
            ),
          ),
        )
        |> or_fail_with(
          "Expected the operation to keep independent helper and organization budgets with the application tree",
        )
      },
    ),
    it("replace only the tree budget and preserve every inherited scope", fn() {
      // Arrange
      let tree = create_budget(CostCap(ReportedSpend, dollars(5)))
      let organization = create_budget(CostCap(Reservation, dollars(5)))
      let child = create_budget(RequestCap(200))
      let inherited = [
        OrganizationBudget(nil, organization),
        HelperBudget(max, child),
      ]
      let defaults =
        create_controls()
        |> set_limits(
          create_limits() |> set_max_concurrent_agents(capacity(10)),
        )
        |> set_budget(tree)
      let assert Ok(registry) =
        create_config() |> set_defaults(defaults) |> validate_config
      let replacement =
        create_budget(TokenCap(Reservation, TotalTokens, 2_000_000))
      let run = create_controls() |> set_budget(replacement)

      // Act
      let actual = require_controls(run, registry, inherited:)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ResolvedControls(
          Shape(depth(3), capacity(10), 50, CountUnfinished),
          replacement,
          inherited,
        )),
      )
      |> or_fail_with(
        "Expected the operation to replace only the tree budget and preserve every inherited scope",
      )
    }),
    it("retain separate identities for equal definitions", fn() {
      // Arrange
      let tree = create_budget(RequestCap(200))

      // Act
      let actual =
        managed_controls(
          tree,
          defaults: create_limits(),
          overrides: create_limits(),
          inherited: [HelperBudget(nil, tree), HelperBudget(max, tree)],
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          ResolvedControls(
            Shape(depth(3), capacity(20), 50, CountUnfinished),
            tree,
            [
              HelperBudget(nil, tree),
              HelperBudget(max, tree),
            ],
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain separate identities for equal definitions",
      )
    }),
    it("keep a configured budget local to its own registry", fn() {
      // Arrange
      let tree = create_budget(RequestCap(200))
      let base = create_config()
      let assert Ok(_configured) =
        base
        |> set_defaults(create_controls() |> set_budget(tree))
        |> validate_config
      let assert Ok(other) = validate_config(base)

      // Act
      let actual = require_controls(create_controls(), other, inherited: [])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid("Budget not set", AgentError(None, None, BudgetNotSet))),
      )
      |> or_fail_with(
        "Expected the operation to keep a configured budget local to its own registry",
      )
    }),
  ])
}
