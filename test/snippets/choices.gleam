import dream_agent/schema.{type Schema, enum_schema, list_schema}

pub type Verdict {
  Approve
  Block
  Escalate
}

pub fn verdicts() -> Schema(List(Verdict)) {
  enum_schema(#("approve", Approve), [
    #("block", Block),
    #("escalate", Escalate),
  ])
  |> list_schema()
}
