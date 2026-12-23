import dream_agent/provider.{create_settings, get_base_url, set_base_url}
import gleam/option.{type Option}

pub fn settings() -> Option(String) {
  create_settings() |> set_base_url("https://example.invalid") |> get_base_url
}
