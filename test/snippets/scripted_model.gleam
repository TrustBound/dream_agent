import dream_agent/mock_model.{create_mock_model}
import dream_agent/provider.{type Model, ModelOptions}

pub fn scripted_model() -> Model {
  create_mock_model(id: "orders", options: ModelOptions([]))
}
