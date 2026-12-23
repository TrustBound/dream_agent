import dream_agent/config.{type Config, add_provider, create_test_config}
import dream_agent/provider.{type Provider}

pub fn offline_test(fixture: Provider) -> Config(Nil) {
  create_test_config() |> add_provider(fixture)
}
