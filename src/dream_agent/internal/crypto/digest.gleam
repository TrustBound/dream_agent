//// Use the shared OTP SHA-256 operation for protocol digests.

@external(erlang, "dream_agent_signing_ffi", "hash")
pub fn build_hash(data: BitArray) -> BitArray
