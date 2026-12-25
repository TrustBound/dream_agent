import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Issuer, get_issuer_locations}
import dream_errors.{type Error}

pub fn issuer_locations(
  issuer: Issuer,
) -> Result(List(String), Error(AgentError)) {
  get_issuer_locations(issuer, server: "catalog")
}
