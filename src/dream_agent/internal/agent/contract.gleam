//// Local equality for heterogeneous agent values and registered codecs.
//// Never decode, invoke or persist the retained pair.

/// Opaque outside the runtime's equality operation.
pub type LocalContract

/// Hold both values unchanged for an exact comparison in this VM.
@external(erlang, "dream_agent_config_ffi", "local_contract")
pub fn create_contract(value: value, context: context) -> LocalContract
