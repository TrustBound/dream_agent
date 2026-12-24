import dream_agent/limit.{
  type Budget, type SpendMode, TokenCap, TotalTokens, create_budget,
}

pub fn token_budget(tokens: Int, mode mode: SpendMode) -> Budget {
  create_budget(TokenCap(mode:, kind: TotalTokens, tokens:))
}
