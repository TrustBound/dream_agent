//// Register pure checks for effective inputs and complete replies.
//// The harness still controls authorization and which readers may see content.

/// A named check for one direction of text.
pub type Guardrail {
  /// Applied to each effective input before model use.
  InputGuardrail(name: String, check: fn(String) -> Verdict)
  /// Applied to the complete draft before release.
  OutputGuardrail(name: String, check: fn(String) -> Verdict)
}

/// Text at an explicit boundary. A draft fragment is never a complete reply.
pub type Content {
  /// Include any changes made by a hook.
  InputText(text: String)
  /// Check the entire value that will be displayed.
  OutputText(text: String)
}

/// The decision for one check.
pub type Verdict {
  /// Continue to the other checks.
  Pass
  /// Stop the run with a private reason.
  Trip(reason: String)
}

/// Define an input check. Use a deterministic callback without side effects.
///
/// ### Check incoming requests and outgoing replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarded_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_guardrail, agent, model}
/// import dream_agent/guardrail.{
///   type Verdict, Pass, Trip, input_guardrail, output_guardrail,
/// }
/// import dream_agent/provider.{type Model}
/// import gleam/string.{contains}
///
/// pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
///   agent(name: "help")
///   |> model(selected)
///   |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
///   |> add_guardrail(output_guardrail(name: "links", check: check_reply))
/// }
///
/// fn check_request(text: String) -> Verdict {
///   case contains(text, "api_key=") {
///     True -> Trip("Remove credentials")
///     False -> Pass
///   }
/// }
///
/// fn check_reply(text: String) -> Verdict {
///   case contains(text, "internal.example") {
///     True -> Trip("Private link")
///     False -> Pass
///   }
/// }
/// ```
pub fn input_guardrail(
  name name: String,
  check check: fn(String) -> Verdict,
) -> Guardrail {
  InputGuardrail(name, check)
}

/// Define an output check. The reason for a trip is a developer diagnostic.
///
/// ### Check incoming requests and outgoing replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarded_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_guardrail, agent, model}
/// import dream_agent/guardrail.{
///   type Verdict, Pass, Trip, input_guardrail, output_guardrail,
/// }
/// import dream_agent/provider.{type Model}
/// import gleam/string.{contains}
///
/// pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
///   agent(name: "help")
///   |> model(selected)
///   |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
///   |> add_guardrail(output_guardrail(name: "links", check: check_reply))
/// }
///
/// fn check_request(text: String) -> Verdict {
///   case contains(text, "api_key=") {
///     True -> Trip("Remove credentials")
///     False -> Pass
///   }
/// }
///
/// fn check_reply(text: String) -> Verdict {
///   case contains(text, "internal.example") {
///     True -> Trip("Private link")
///     False -> Pass
///   }
/// }
/// ```
pub fn output_guardrail(
  name name: String,
  check check: fn(String) -> Verdict,
) -> Guardrail {
  OutputGuardrail(name, check)
}
