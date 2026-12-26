import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type CachePrefix, type Source, load_cache_match}
import dream_errors.{type Error}
import gleam/set.{type Set}

pub fn reuse_prefix(
  stored: CachePrefix,
  current: CachePrefix,
  audience: AudienceAccess,
  readable: fn(List(Source), AudienceAccess) ->
    Result(Set(Source), Error(AgentError)),
) -> Result(Bool, Error(AgentError)) {
  load_cache_match(stored, current, for: audience, read: readable)
}
