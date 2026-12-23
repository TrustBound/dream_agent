import dream_agent/provider.{
  add_secret_header, create_settings, get_secret_headers,
}

pub fn headers(token: String) -> List(#(String, String)) {
  create_settings()
  |> add_secret_header("authorization", token)
  |> get_secret_headers
}
