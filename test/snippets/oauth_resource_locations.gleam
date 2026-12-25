import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Challenge, type Resource, get_resource_locations}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn resource_locations(
  resource: Resource,
  challenge: Option(Challenge),
) -> Result(List(String), Error(AgentError)) {
  get_resource_locations(resource, challenge, server: "catalog")
}
