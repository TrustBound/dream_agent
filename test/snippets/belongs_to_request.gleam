import dream_agent/provider.{type ModelReceipt, type ModelRequest, match_receipt}

pub fn belongs_to_request(
  request: ModelRequest,
  receipt: ModelReceipt,
) -> Bool {
  match_receipt(request, receipt)
}
