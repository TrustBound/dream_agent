import dream_agent/limit.{
  type Cap, type SpendMode, ConvertedCostCap, CostCap, add_cap, create_budget,
  get_caps,
}
import dream_agent/money.{type Conversion, type Microdollars}

pub fn run_budget(
  amount: Microdollars,
  mode mode: SpendMode,
  converted converted: Int,
  conversion conversion: Conversion,
  converted_mode selected: SpendMode,
) -> List(Cap) {
  create_budget(CostCap(mode:, amount:))
  |> add_cap(ConvertedCostCap(mode: selected, amount: converted, conversion:))
  |> get_caps
}
