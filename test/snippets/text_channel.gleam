import dream_agent/identity.{type DefinitionVersion}
import dream_agent/topic.{type Topic, create_text_topic}

pub fn text_channel(version: DefinitionVersion) -> Topic(String) {
  create_text_topic(name: "notes", version:)
}
