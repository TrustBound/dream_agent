import dream_agent/history.{type History, type Source, get_sources}

pub fn source_chain(view: History) -> List(Source) {
  get_sources(view)
}
