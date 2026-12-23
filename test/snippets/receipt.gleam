import dream_agent/usage.{type Cost, Usage, prices, usage_to_cost}

pub fn receipt() -> Cost {
  let usage = Usage(10, 2, 0, 0, 1, 0)
  let table = prices(version: "catalog-v1")
  usage_to_cost(usage, table, provider: "example", model: "demo")
  // -> PriceNotSet("example", "demo", "catalog-v1", usage)
}
