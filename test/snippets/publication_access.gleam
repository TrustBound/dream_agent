import dream_access.{type Permission, permission}
import dream_agent/access.{type Operation, create_publish_action}
import dream_agent/topic.{type Topic}

pub fn publication_access(topic: Topic(value)) -> Permission(Operation) {
  permission(create_publish_action(topic))
}
