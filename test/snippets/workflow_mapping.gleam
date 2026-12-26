import dream_agent/transition.{
  type History, type Mapping, type Validation, validate_mapping,
}

pub fn check_transition(
  recorded: History,
  proposed: History,
  mapping: List(Mapping),
) -> Validation {
  validate_mapping(recorded, target: proposed, mapping:)
}
