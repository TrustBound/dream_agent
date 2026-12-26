//// Machine-readable causes of definition, input and provider errors.

import dream_access.{type ReviewPolicyRef}
import dream_agent/action.{type AttemptId}
import dream_agent/identity.{type RemoteJobId, type RpcId}
import dream_agent/replay.{type Access}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{type DecodeError as TypeError}
import gleam/json.{type DecodeError}
import gleam/option.{type Option}
import gleam/time/duration.{type Duration}

/// Private evidence from a sandbox backend or session. Never include
/// backend diagnostics in public progress or model input.
pub type SandboxFailure {
  /// The response came from a different remote job.
  RemoteJobChanged(expected: RemoteJobId, received: RemoteJobId)
  /// The service reported a different run or organization for this job.
  RemoteScopeChanged(job: RemoteJobId)
  /// The service reported a different configuration for this job.
  RemoteRestrictionsChanged(job: RemoteJobId)
  /// Another operation's reply cannot confirm this attempt.
  RemoteAttemptChanged(expected: AttemptId, received: AttemptId)
  /// Reconcile any effects directly with the remote service.
  RemoteDisconnected(job: RemoteJobId, reason: Dynamic)
  /// The service accepted a different job and cleanup was also unconfirmed.
  RemoteSetupFailed(problem: SandboxFailure, cleanup: SandboxFailure)
  /// The selected backend cannot provide the requested isolation.
  BackendUnavailable(reason: String)
  /// A different run or organization attempted to use the session.
  SandboxMismatch
  /// The current actor lacks permission for this operation.
  OperationDenied(reason: String)
  /// The backend could not complete the operation.
  OperationFailed(reason: String)
  /// The session was lost. Reconcile any possible effects separately.
  SandboxInterrupted(cleanup: Option(SandboxFailure))
  /// The backend raised an exception. Preserve its private details.
  BackendCrashed(reason: Dynamic)
  /// Cleanup failed. The backend needs reconciliation.
  CleanupFailed(reason: String)
}

/// Private MCP evidence. Remote messages and data may contain secrets.
pub type McpFailure {
  /// OAuth grant binding changed.
  GrantBindingChanged
  /// OAuth grant scopes changed.
  GrantScopesChanged
  /// Invalid OAuth token response.
  InvalidTokenResponse
  /// Invalid resource discovery location.
  InvalidResourceLocation
  /// Invalid issuer discovery location.
  InvalidIssuerLocation
  /// Invalid HTTP authentication challenge.
  InvalidChallenge
  /// Repeated HTTP authentication parameter.
  RepeatedChallengeParameter
  /// The authenticated browser session changed.
  BrowserSessionChanged
  /// The returned browser state does not match.
  BrowserStateChanged
  /// Credential transport belongs to another connection.
  CredentialConnectionChanged
  /// Stored credential binding changed.
  CredentialChanged
  /// Credential loading crashed.
  CredentialLoadCrashed
  /// Credential transport crashed.
  CredentialSendCrashed
  /// The protected resource metadata transport crashed.
  ResourceDiscoveryCrashed
  /// The authorization server metadata transport crashed.
  ServerDiscoveryCrashed
  /// Invalid authorization response encoding.
  InvalidAuthorizationQuery
  /// Repeated authorization response parameter.
  RepeatedAuthorizationParameter
  /// The PKCE verifier violates RFC 7636 section 4.1.
  InvalidCodeVerifier
  /// Missing authorization state.
  MissingBrowserState
  /// Expected an authorization code or an error.
  InvalidAuthorizationResponse
  /// Authorization server refused sign-in.
  AuthorizationRefused
  /// Sign-in state consumption crashed.
  StateConsumptionCrashed
  /// Authorization exchange crashed.
  AuthorizationExchangeCrashed
  /// Protected resource metadata names a different resource.
  AuthorizationResourceChanged
  /// The selected issuer is absent from the resource metadata.
  AuthorizationIssuerUnlisted
  /// The authorization issuer changed.
  AuthorizationIssuerChanged
  /// The advertised authorization issuer is missing.
  AuthorizationIssuerMissing
  /// The sign-in binding changed.
  AuthorizationBindingChanged
  /// The subprocess closed stdout with an unfinished JSON-RPC line.
  UnfinishedLine
  /// The request-scoped exchange ended before a final reply.
  PostInterrupted(id: RpcId)
  /// The transport returned a response from another request.
  WrongResponse(expected: RpcId, received: RpcId)
  /// The request or response body could not be transported.
  PostFailed(reason: Dynamic)
  /// A non-success HTTP status accompanied by a failed JSON reply.
  RejectedPost(status: Int, reason: McpFailure)
  /// The response failed HTTP status or media-type validation.
  InvalidHttpResponse(status: Int, content_type: String)
  /// A stream ended in a partial event or could not be decoded.
  InvalidEvent(reason: ProviderFailure)
  /// The transport owner or its connection process exited.
  ConnectionLost
  /// A probe is pending or the connection's protocol era is already known.
  DiscoveryConflict
  /// This session has no negotiated support for the requested content.
  ContentUnavailable(errors: List(TypeError))
  /// A tool list was invalidated before its response arrived.
  ToolListChanged
  /// The durable call, evidence or reviewed version no longer matches.
  InputChanged
  /// The journal does not hold a complete set of responses.
  InputPending
  /// No matching elicitation mode was negotiated for this input.
  InputUnsupported
  /// The tool request did not negotiate tasks with this peer.
  TaskUnsupported
  /// The task, endpoint or originating action no longer matches.
  TaskBindingChanged
  /// No polling can proceed for the recovered state.
  TaskUnavailable
  /// A caller supplied a nonpositive fallback polling interval.
  InvalidPollInterval
  /// The caller changed authorization contexts between pages.
  CatalogAudienceChanged
  /// An outbound ID was already used by this client on this connection.
  ReusedRequest(id: RpcId)
  /// There is no outstanding local request for this exact ID.
  UnmatchedResponse(id: RpcId)
  /// The document was invalid JSON or contained trailing input.
  InvalidDocument
  /// Repeated JSON keys would make the message ambiguous.
  RepeatedMember
  /// This combination of JSON-RPC fields does not identify a message.
  InvalidEnvelope
  /// A field did not match the wire type.
  InvalidPacket(errors: List(TypeError))
  /// A server failure. A peer may omit an unreadable request ID.
  RemoteFailure(
    id: Option(RpcId),
    code: Int,
    message: String,
    data: Option(Dynamic),
  )
}

/// A script stop without source text, interpreter state or private diagnostics.
pub type ScriptError {
  /// The active script clock expired.
  TimeLimit(milliseconds: Int)
  /// The VM sampled this much work at the stop.
  ReductionLimit(reductions: Int)
  /// A trusted observer confirmed a worker heap stop.
  HeapLimit(words: Int)
  /// A checked string operation exceeded its byte allowance.
  StringTooLong(bytes: Int)
  /// The Lua source could not be parsed.
  InvalidLua
  /// The script raised a Lua error.
  LuaError
  /// The complete returned values did not satisfy the supplied decoder.
  InvalidScriptResult
  /// An independent record confirms cancellation.
  ScriptCancelled
  /// A kill signal did not reveal its cause.
  WorkerKilled
  /// The optional interpreter could not complete the operation.
  InterpreterFailed
  /// A host request did not match the declared Lua interface.
  InvalidScriptCall
  /// The alias was absent or did not match its registered definition.
  AgentNotAllowed(alias: String)
  /// A job or journal failed to provide a committed reply.
  ScriptHostFailed
  /// The saved parent, script revision or source changed.
  ScriptIdentityChanged
  /// First call position whose arguments, operation or receipt changed.
  ScriptDiverged(call: Int)
}

/// Workflow journal faults. A child's own error remains separate.
pub type WorkflowFailure {
  /// The sandbox stopped before delivering an accepted value.
  ScriptFailed(problem: ScriptError)
  /// The recorded request, child or result no longer fits the invocation.
  WorkflowChanged(key: String)
  /// The scheduler returned before all admitted results were available.
  WorkflowIncomplete(key: String)
  /// A required stored result was removed.
  WorkflowResultMissing(key: String)
  /// The current access or version check refused the historical step.
  WorkflowUnavailable(key: String, access: Access)
}

/// A file cannot register an unknown model or add an unoffered tool.
pub type AgentFileFault {
  /// The source has invalid delimiters or unsupported header syntax.
  MalformedAgentHeader
  /// A required field is absent or the field has the wrong type.
  InvalidAgentField(name: String)
  /// The requested model alias is outside the approved registry.
  MissingFileModel(name: String)
  /// These names were absent from the current tool offer.
  MissingFileTools(names: List(String))
}

/// A problem in a definition supplied by the caller.
pub type ConfigFault {
  /// Use the caller's reference for diagnosis without copying instructions.
  InvalidAgentFile(reference: String, fault: AgentFileFault)
  /// An authorized skill folder lacks its root SKILL.md file.
  MissingSkillDocument
  /// The optional allowed-tools declaration is present but is not text.
  NonTextSkillTools
  /// A skill source lacks its opening metadata delimiter.
  MissingFrontmatter
  /// A skill header uses malformed or unsupported mapping syntax.
  InvalidSkillHeader
  /// A skill header repeats a mapping key.
  DuplicateSkillField
  /// A skill source lacks its closing metadata delimiter.
  UnclosedFrontmatter
  /// The decoded header has no name entry.
  MissingSkillName
  /// The decoded name is not text.
  NonTextSkillName
  /// The normalized name falls outside the Agent Skills character range.
  InvalidSkillNameLength
  /// The normalized name has unsupported spelling.
  InvalidSkillSpelling
  /// The normalized folder basename differs from the normalized name.
  SkillFolderMismatch
  /// The decoded header has no description entry.
  MissingSkillDescription
  /// The decoded description is not text.
  NonTextSkillDescription
  /// The optional compatibility field is present but not text.
  NonTextSkillCompatibility
  /// The environment description exceeds the portable field length.
  InvalidSkillCompatibilityLength
  /// A blank or oversized description cannot be exported to Agent Skills.
  InvalidSkillDescriptionLength
  /// Enabled corrections require a positive count of additional answers.
  InvalidCorrectionCount(value: Int)
  /// The managed recovery threshold must be a positive stored count.
  InvalidCrashThreshold(value: Int)
  /// AllowRestarts requires a positive restart count.
  InvalidRestartCount(value: Int)
  /// A revision stage must review its first draft.
  InvalidReviewCount(value: Int)
  /// The requested minimum is outside the assigned group's positive range.
  InvalidSuccessCount(count: Int, agents: Int)
  /// A run tree must admit at least its lead.
  InvalidAgentCapacity(value: Int)
  /// MaxDepth requires a positive number of levels.
  InvalidTreeDepth(value: Int)
  /// Enabled message caps require a positive allowance.
  InvalidMessageCount(value: Int)
  /// The built-in batch runner requires positive read capacity.
  InvalidReadCapacity(value: Int)
  /// The restart period in seconds must be positive.
  InvalidRestartPeriod(value: Int)
  /// ShutdownGrace requires a positive duration.
  InvalidRegistryShutdown(value: Int)
  /// The Lua worker needs a heap supported by this VM.
  InvalidScriptHeap(words: Int)
  /// Checked string construction requires a positive byte count.
  InvalidStringBudget(bytes: Int)
  /// Active script time must fit a positive Erlang receive timeout.
  InvalidScriptDuration(duration: Duration)
  /// A work check must fit a positive Erlang receive timeout.
  InvalidWorkInterval(interval: Duration)
  /// A script must have a positive budget of VM reductions.
  InvalidScriptWork(reductions: Int)
  /// Keeping a waiting process warm requires a positive duration.
  InvalidWarmDuration(duration: Duration)
  /// A publication window must be explicitly positive.
  InvalidPublicationWindow(duration: Duration)
  /// A token threshold cannot describe a negative quantity.
  InvalidTokenThreshold(value: Int)
  /// A protected suffix counts observations, including protected tools.
  InvalidRecentCount(value: Int)
  /// The supplied model counter did not return a token count.
  InvalidTokenMeasurement(value: Int)
  /// No model or executable stage has been supplied.
  MissingExecution
  /// The schedule must select a valid cadence and a named topic.
  ScheduleInvalid(name: String)
  /// The stored period or instant would lose precision.
  SchedulePrecisionLoss(name: String)
  /// A clock signal names a schedule absent from this runtime.
  UnknownSchedule(name: String)
  /// More than one plan could receive the same stored occurrence.
  DuplicateSchedule(name: String)
  /// Active display names must select a unique route.
  DuplicateAgentName(name: String)
  /// Two adapters have the same routing name.
  DuplicateProvider(name: String)
  /// One scoped policy version names more than one review schedule.
  DuplicateReviewSchedule(reference: ReviewPolicyRef)
  /// Two implementations share an exact policy identity and version.
  DuplicateReviewPolicy(reference: ReviewPolicyRef)
  /// An object declares one property more than once.
  DuplicateField(name: String)
  /// Two choices have the same JSON string label.
  DuplicateChoice(label: String)
  /// The route needs the classifier's declared choices to bind its targets.
  ExpectedRouteChoices

  /// Forms describe objects with named fields.
  ExpectedFormObject
  /// A password must be exchanged outside the question channel.
  PasswordField(name: String)
  /// A field continuation ended in a scalar or array instead of an object.
  InvalidFieldContinuation(name: String)
}

/// A location in the input, independent of the spelling of property names.
pub type PathPart {
  /// An exact JSON object key, including dots and digits.
  Field(String)
  /// A zero-based array position.
  Index(Int)
}

/// A typed reason for rejection at a particular point in a document.
pub type InputFault {
  /// The JSON parser rejected the document. Its diagnostic may include input.
  MalformedJson(DecodeError)
  /// The JSON value did not have the declared type.
  WrongType(List(TypeError))
  /// A required key was absent.
  MissingField
  /// The object contained a key outside the schema.
  UnexpectedField
  /// A string did not identify a declared choice.
  UnknownChoice
  /// One label appeared more than once in a selection.
  RepeatedSelection
  /// The question asks the respondent to choose a single answer.
  MultipleSelections
  /// A field continuation changed the definition in response to input.
  ChangedDefinition
}

/// A path in root-to-leaf order and the reason decoding failed there.
pub type SchemaFault {
  /// An empty path refers to the entire document.
  SchemaFault(path: List(PathPart), reason: InputFault)
}

/// A request that cannot be represented faithfully by this adapter.
pub type RequestFault {
  /// The configured Bedrock endpoint was not a host authority.
  InvalidBedrockHost
  /// The AWS signing scope requires a region name.
  InvalidSigningRegion
  /// The operation requires a model identifier in one path segment.
  InvalidModelId
  /// The tools and their immediately following observations do not match.
  InvalidToolCorrelation
  /// The image input requires an explicit fidelity setting.
  MissingImageDetail
  /// A binary attachment ends partway through a byte.
  PartialByte
  /// A plain text attachment is not UTF-8.
  InvalidTextDocument
  /// No available document source represents this media type.
  UnsupportedDocument
  /// Signed reasoning needs a compatible provider binding.
  UnsupportedReasoning
  /// A private provider item has no known representation.
  UnsupportedProviderItem
  /// The adapter cannot apply these model-specific settings.
  UnsupportedModelOptions
  /// The chosen wire profile cannot send these tool definitions.
  UnsupportedTools
  /// The selected model cannot represent the requested reasoning effort.
  UnsupportedEffort
  /// The requested image input cannot be represented by this profile.
  UnsupportedImage
  /// The requested structured output is unavailable.
  UnsupportedOutput
  /// The requested prompt caching mode is unavailable.
  UnsupportedCache
  /// The requested server context features are unavailable.
  UnsupportedContext
}

/// Domain failures returned by provider adapters. Keep raw details private.
/// A failed response is not evidence that repeating the call is safe.
pub type ProviderFailure {
  /// The next scripted exchange expected a different request.
  UnexpectedRequest(expected_reference: String)
  /// The test supplied no further exchanges.
  ScriptExhausted
  /// The owner exited or the test stopped this script.
  ScriptStopped
  /// Provider-reported delay evidence, when available.
  RateLimited(retry_after_milliseconds: Option(Int))
  /// The provider refused spend.
  SpendCapReached
  /// The provider could not accept the request.
  Overloaded
  /// The local encoder refused the request before any transport work.
  InvalidRequest(reason: RequestFault)
  /// A provider response rejected the request.
  RequestRejected(status: Int, code: String, message: String)
  /// Authentication failed.
  CredentialsRejected
  /// The adapter could not reach the provider.
  ConnectionFailed(message: String)
  /// A stream was interrupted and work may have occurred.
  StreamBroken(message: String)
  /// The provider returned an error within an established stream.
  StreamRejected(code: String, message: String)
  /// A terminal failure attached to a specific provider response.
  ResponseFailed(id: String, code: String, message: String)
  /// The JSON error may contain private data. Keep it in developer diagnostics.
  InvalidProviderData(reason: DecodeError)
  /// The adapter could not interpret the response.
  ResponseUnreadable(message: String)
  /// The request names a different adapter.
  ProviderMismatch
  /// The previous or returned state belongs to another provider or context.
  StateMismatch
}

/// A failure while preparing the host application's SQL files.
pub type MigrationFault {
  /// The command did not supply a destination.
  InvalidCopyCommand
  /// A migration sorts after the copy instant.
  FutureMigration(existing: String, current: String)
  /// The first new timestamp belongs to an existing migration.
  TimestampInUse(stamp: String)
  /// The application folder could not be listed.
  FolderNotRead(folder: String, code: String)
  /// The installed package directory could not be resolved.
  PackageNotFound(code: String)
  /// A packaged SQL file could not be read.
  SourceNotRead(path: String, code: String)
  /// A new file could not be written exclusively.
  DestinationNotWritten(path: String, code: String)
}

/// Observations that prevent safe managed startup.
pub type IsolationFault {
  /// The probe could not see the row it just created.
  HiddenProbe
  /// A different organization could also read the probe.
  ExposedProbe
  /// Row security was absent or the ordinary table owner was exempt.
  InactivePolicy
}

/// Private causes for a remote agent exchange.
pub type RemoteAgentFailure {
  /// The card does not describe the configured interface or mode.
  InterfaceUnavailable
  /// The current action and the recorded remote task disagree.
  TaskChanged
  /// The response belongs to another JSON-RPC exchange.
  CorrelationChanged
  /// The peer returned an invalid card or response shape.
  InvalidRemoteValue(errors: List(TypeError))
  /// A JSON-RPC wire failure, retained privately for diagnosis.
  RemoteProtocolFailure(reason: McpFailure)
  /// Damaged server-sent event framing.
  RemoteEventFailure(reason: ProviderFailure)
  /// The response type or event order is invalid for this request.
  UnexpectedRemoteReply
  /// No correlated event arrived before end of stream.
  MissingRemoteReply
}

/// An invalid embedding response. Do not retain private text or vectors.
pub type EmbeddingFailure {
  /// The offline fixture did not expect these inputs.
  UnexpectedDocuments
  /// No input exists at the reported position.
  UnexpectedEmbedding(index: Int)
  /// A second result for the same input.
  DuplicateEmbedding(index: Int)
  /// A position was left unanswered.
  MissingEmbedding(index: Int)
  /// The result does not belong to the declared vector space.
  WrongDimensions(index: Int, expected: Int, actual: Int)
}
