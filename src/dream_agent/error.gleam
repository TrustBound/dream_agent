//// Public failure context. Keep private causes out of display text.

import dream_agent/failure.{
  type ProviderFailure, AuthorizationBindingChanged,
  AuthorizationExchangeCrashed, AuthorizationIssuerChanged,
  AuthorizationIssuerMissing, AuthorizationIssuerUnlisted, AuthorizationRefused,
  AuthorizationResourceChanged, BackendCrashed, BackendUnavailable,
  BrowserSessionChanged, BrowserStateChanged, CatalogAudienceChanged,
  CleanupFailed, ConnectionFailed, ConnectionLost, ContentUnavailable,
  CorrelationChanged, CredentialChanged, CredentialConnectionChanged,
  CredentialLoadCrashed, CredentialSendCrashed, DestinationNotWritten,
  DiscoveryConflict, DuplicateAgentName, DuplicateProvider,
  DuplicateReviewPolicy, DuplicateReviewSchedule, DuplicateSchedule,
  DuplicateSkillField, ExposedProbe, FolderNotRead, FutureMigration,
  GrantBindingChanged, GrantScopesChanged, HiddenProbe, InactivePolicy,
  InputChanged, InputPending, InputUnsupported, InterfaceUnavailable,
  InvalidAgentCapacity, InvalidAgentFile, InvalidAuthorizationQuery,
  InvalidAuthorizationResponse, InvalidChallenge, InvalidCodeVerifier,
  InvalidCopyCommand, InvalidCorrectionCount, InvalidCrashThreshold,
  InvalidDocument, InvalidEnvelope, InvalidEvent, InvalidHttpResponse,
  InvalidIssuerLocation, InvalidMessageCount, InvalidPacket, InvalidPollInterval,
  InvalidPublicationWindow, InvalidReadCapacity, InvalidRecentCount,
  InvalidRegistryShutdown, InvalidRemoteValue, InvalidRequest,
  InvalidResourceLocation, InvalidRestartCount, InvalidRestartPeriod,
  InvalidReviewCount, InvalidScriptDuration, InvalidScriptHeap,
  InvalidScriptWork, InvalidSkillCompatibilityLength,
  InvalidSkillDescriptionLength, InvalidSkillHeader, InvalidSkillNameLength,
  InvalidSkillSpelling, InvalidStringBudget, InvalidSuccessCount,
  InvalidTokenMeasurement, InvalidTokenResponse, InvalidTokenThreshold,
  InvalidTreeDepth, InvalidWarmDuration, InvalidWorkInterval,
  MissingBrowserState, MissingExecution, MissingFrontmatter, MissingRemoteReply,
  MissingSkillDescription, MissingSkillDocument, MissingSkillName,
  NonTextSkillCompatibility, NonTextSkillDescription, NonTextSkillName,
  NonTextSkillTools, OperationDenied, OperationFailed, Overloaded,
  PackageNotFound, PostFailed, PostInterrupted, ProviderMismatch, RejectedPost,
  RemoteAttemptChanged, RemoteDisconnected, RemoteEventFailure, RemoteFailure,
  RemoteJobChanged, RemoteProtocolFailure, RemoteRestrictionsChanged,
  RemoteScopeChanged, RemoteSetupFailed, RepeatedAuthorizationParameter,
  RepeatedChallengeParameter, RepeatedMember, ResourceDiscoveryCrashed,
  ReusedRequest, SandboxInterrupted, SandboxMismatch, ScheduleInvalid,
  SchedulePrecisionLoss, ScriptDiverged, ScriptExhausted, ScriptFailed,
  ScriptIdentityChanged, ScriptStopped, ServerDiscoveryCrashed,
  SkillFolderMismatch, SourceNotRead, StateConsumptionCrashed, StateMismatch,
  TaskBindingChanged, TaskChanged, TaskUnavailable, TaskUnsupported,
  TimestampInUse, ToolListChanged, UnclosedFrontmatter, UnexpectedRemoteReply,
  UnexpectedRequest, UnfinishedLine, UnknownSchedule, UnmatchedResponse,
  WorkflowChanged, WorkflowIncomplete, WorkflowResultMissing,
  WorkflowUnavailable, WrongResponse,
}
import dream_agent/identity.{type RunId}
import dream_agent/outcome.{
  type Outcome, AmbiguousAgent, AmbiguousToolCalls, AnswerInvalid, AnswerRefused,
  AttemptConflict, AttemptNotFound, BudgetChanged, BudgetNotSet, BudgetReached,
  BudgetScopeMismatch, ConfigInvalid, ContentRemoved, CopyFailed,
  CrashThresholdReached, DecisionChanged, DecisionClosed, DecisionNotFound,
  DefinitionUnavailable, EditDoesNotFit, EmbeddingFailed, ExposureUnbounded,
  FeedMismatch, GuardrailCrashed, GuardrailRejected, HistoryDenied,
  InvalidAllowance, InvalidHelperId, InvalidRateHeader, InvalidRule,
  InvalidStepReply, InvalidUsage, IsolationFailed, LimitReached, McpFailed,
  MessageInvalid, MigrationConflict, ModelStepMismatch, ModelStepUnavailable,
  ModelTaskFailed, ModelTaskInterrupted, OutputPending, OwnershipLost,
  PlaybackExhausted, PlaybackKeyConflict, PlaybackStopped, PriceNotSet,
  ProviderFailed, ProviderGateMissing, ProviderGateStopped, ProviderTurnClosed,
  RealModelCallRefused, ReceiptConflict, RecordingMismatch, RemoteAgentFailed,
  RepeatedRateHeader, RuleBindingChanged, RuleNotFound, RuleScopeMismatch,
  RunChanged, RunFinished, RunNotFound, RuntimeNotFound, RuntimeStartFailed,
  RuntimeStopFailed, SandboxFailed, SchemaOutOfDate, StandInChanged,
  StandInUnavailable, StartRefused, StartReviewRequired, StoredInputInvalid,
  StoredOutputInvalid, SubscriberUnavailable, TeamChanged, ToolBindingMismatch,
  ToolRunnerFailed, TrippedGuardrail, UnknownAgent, UnknownProvider,
  WorkflowFailed,
}
import dream_errors.{
  type Error, Conflict, Failed, Invalid, NotFound, Unavailable, get_cause,
  get_message,
}
import gleam/option.{type Option}

/// A failure from an execution or standalone operation.
pub type AgentError {
  /// A standalone check may have neither a run nor an agent.
  AgentError(run_id: Option(RunId), agent: Option(String), reason: Reason)
}

/// Execution causes and their constructors live in dream_agent/outcome.
pub type Reason =
  outcome.Reason

/// Convert a typed failure without losing its provenance or payload.
///
/// ### Report the category of a refusal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refusal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{AgentError, agent_error_to_dream_error, format_error}
/// import dream_agent/outcome.{AnswerRefused, WrongOrganization}
/// import dream_errors.{get_kind_name}
/// import gleam/option.{None}
///
/// pub fn refusal() -> #(String, String) {
///   let cause = AgentError(None, None, AnswerRefused(WrongOrganization))
///   let error = agent_error_to_dream_error(cause)
///   #(get_kind_name(error), format_error(cause))
/// }
/// ```
pub fn agent_error_to_dream_error(error: AgentError) -> Error(AgentError) {
  case error.reason {
    GuardrailRejected(_, _) -> Invalid("Guardrail rejected content", error)
    GuardrailCrashed(_, _) -> Failed("Guardrail check failed", error)
    InvalidRateHeader(_, _) -> Invalid("Invalid rate header", error)
    RepeatedRateHeader(_, _) -> Invalid("Repeated rate header", error)
    InvalidAllowance -> Invalid("Invalid stated allowance", error)
    ProviderGateMissing -> NotFound("Provider gate missing", error)
    ProviderGateStopped -> Unavailable("Provider gate stopped", error)
    ProviderTurnClosed -> Conflict("Provider turn closed", error)
    ProviderFailed(_, failure) -> provider_failure_to_error(error, failure)
    SandboxFailed(RemoteJobChanged(..)) -> Conflict("Remote job changed", error)
    SandboxFailed(RemoteScopeChanged(_)) ->
      Conflict("Remote scope changed", error)
    SandboxFailed(RemoteRestrictionsChanged(_)) ->
      Conflict("Remote restrictions changed", error)
    SandboxFailed(RemoteAttemptChanged(..)) ->
      Conflict("Remote attempt changed", error)
    SandboxFailed(RemoteDisconnected(..)) ->
      Unavailable("Remote sandbox disconnected", error)
    SandboxFailed(RemoteSetupFailed(..)) ->
      Failed("Remote setup and cleanup failed", error)
    SandboxFailed(BackendUnavailable(_)) ->
      Unavailable("Sandbox backend unavailable", error)
    SandboxFailed(SandboxMismatch) -> Conflict("Sandbox scope changed", error)
    SandboxFailed(OperationDenied(_)) ->
      Failed("Sandbox operation denied", error)
    SandboxFailed(OperationFailed(_)) ->
      Failed("Sandbox operation failed", error)
    SandboxFailed(SandboxInterrupted(_)) ->
      Unavailable("Sandbox session interrupted", error)
    SandboxFailed(BackendCrashed(_)) -> Failed("Sandbox backend crashed", error)
    SandboxFailed(CleanupFailed(_)) -> Failed("Sandbox cleanup failed", error)
    RemoteAgentFailed(InterfaceUnavailable) ->
      Unavailable("Remote interface unavailable", error)
    RemoteAgentFailed(TaskChanged) -> Conflict("Remote task changed", error)
    RemoteAgentFailed(CorrelationChanged) ->
      Conflict("Remote response mismatch", error)
    RemoteAgentFailed(InvalidRemoteValue(_)) ->
      Invalid("Invalid remote agent data", error)
    RemoteAgentFailed(RemoteProtocolFailure(_)) ->
      Failed("Remote exchange failed", error)
    RemoteAgentFailed(RemoteEventFailure(_)) ->
      Invalid("Invalid agent event stream", error)
    RemoteAgentFailed(UnexpectedRemoteReply) ->
      Invalid("Unexpected remote reply", error)
    RemoteAgentFailed(MissingRemoteReply) ->
      Unavailable("Remote reply missing", error)
    McpFailed(_, InvalidAuthorizationQuery) ->
      Invalid("Invalid authorization response encoding", error)
    McpFailed(_, RepeatedAuthorizationParameter) ->
      Invalid("Repeated authorization response parameter", error)
    McpFailed(_, BrowserSessionChanged) ->
      Invalid("The authenticated browser session changed", error)
    McpFailed(_, BrowserStateChanged) ->
      Invalid("The returned browser state does not match", error)
    McpFailed(_, InvalidChallenge) ->
      Invalid("Invalid HTTP authentication challenge", error)
    McpFailed(_, RepeatedChallengeParameter) ->
      Invalid("Repeated HTTP authentication parameter", error)
    McpFailed(_, InvalidResourceLocation) ->
      Invalid("Invalid resource discovery location", error)
    McpFailed(_, InvalidIssuerLocation) ->
      Invalid("Invalid issuer discovery location", error)
    McpFailed(_, InvalidTokenResponse) ->
      Invalid("Invalid OAuth token response", error)
    McpFailed(_, GrantBindingChanged) ->
      Invalid("OAuth grant binding changed", error)
    McpFailed(_, GrantScopesChanged) ->
      Invalid("OAuth grant scopes changed", error)
    McpFailed(_, InvalidCodeVerifier) -> Invalid("Invalid PKCE verifier", error)
    McpFailed(_, MissingBrowserState) ->
      Invalid("Missing authorization state", error)
    McpFailed(_, InvalidAuthorizationResponse) ->
      Invalid("Expected an authorization code or an error", error)
    McpFailed(_, AuthorizationRefused) ->
      Failed("Authorization server refused sign-in", error)
    McpFailed(_, StateConsumptionCrashed) ->
      Failed("Sign-in state consumption crashed", error)
    McpFailed(_, AuthorizationExchangeCrashed) ->
      Failed("Authorization exchange crashed", error)
    McpFailed(_, ResourceDiscoveryCrashed) ->
      Failed("Protected resource discovery crashed", error)
    McpFailed(_, ServerDiscoveryCrashed) ->
      Failed("Authorization server discovery crashed", error)
    McpFailed(_, CredentialConnectionChanged) ->
      Invalid("Credential transport belongs to another connection", error)
    McpFailed(_, CredentialChanged) ->
      Invalid("Stored credential binding changed", error)
    McpFailed(_, CredentialLoadCrashed) ->
      Failed("Credential loading crashed", error)
    McpFailed(_, CredentialSendCrashed) ->
      Failed("Credential transport crashed", error)
    McpFailed(_, AuthorizationResourceChanged) ->
      Invalid("Protected resource metadata names a different resource", error)
    McpFailed(_, AuthorizationIssuerUnlisted) ->
      Invalid("The selected issuer is absent from the resource metadata", error)
    McpFailed(_, AuthorizationIssuerChanged) ->
      Invalid("The authorization issuer changed", error)
    McpFailed(_, AuthorizationIssuerMissing) ->
      Invalid("The advertised authorization issuer is missing", error)
    McpFailed(_, AuthorizationBindingChanged) ->
      Invalid("The sign-in binding changed", error)
    McpFailed(_, UnfinishedLine) -> Invalid("Unfinished MCP line", error)
    McpFailed(_, PostInterrupted(_)) ->
      Unavailable("MCP exchange interrupted", error)
    McpFailed(_, WrongResponse(..)) ->
      Conflict("MCP response ID changed", error)
    McpFailed(_, RejectedPost(..)) -> Failed("MCP HTTP request rejected", error)
    McpFailed(_, PostFailed(_)) -> Failed("MCP transport failed", error)
    McpFailed(_, InvalidHttpResponse(..)) ->
      Invalid("Invalid MCP HTTP response", error)
    McpFailed(_, InvalidEvent(_)) -> Invalid("Invalid MCP event stream", error)
    McpFailed(_, ConnectionLost) -> Unavailable("MCP connection closed", error)
    McpFailed(_, ContentUnavailable(_)) ->
      Failed("MCP content capability unavailable", error)
    McpFailed(_, InputChanged) -> Conflict("MCP input binding changed", error)
    McpFailed(_, InputPending) ->
      Conflict("MCP input responses incomplete", error)
    McpFailed(_, InputUnsupported) ->
      Invalid("Unsupported MCP input request", error)
    McpFailed(_, TaskUnsupported) ->
      Invalid("MCP tasks were not negotiated", error)
    McpFailed(_, TaskBindingChanged) ->
      Conflict("MCP task binding changed", error)
    McpFailed(_, TaskUnavailable) ->
      Conflict("MCP task is not available for polling", error)
    McpFailed(_, InvalidPollInterval) ->
      Invalid("MCP polling delay must be positive", error)
    McpFailed(_, CatalogAudienceChanged) ->
      Conflict("MCP catalog audience changed", error)
    McpFailed(_, ToolListChanged) -> Conflict("MCP tool list changed", error)
    McpFailed(_, DiscoveryConflict) ->
      Conflict("MCP discovery already started", error)
    McpFailed(_, ReusedRequest(_)) -> Conflict("MCP request ID reused", error)
    McpFailed(_, UnmatchedResponse(_)) ->
      NotFound("MCP request unavailable", error)
    McpFailed(_, InvalidDocument)
    | McpFailed(_, RepeatedMember)
    | McpFailed(_, InvalidEnvelope)
    | McpFailed(_, InvalidPacket(_)) -> Invalid("Invalid MCP message", error)
    McpFailed(_, RemoteFailure(..)) ->
      Failed("MCP server returned an error", error)
    WorkflowFailed(ScriptFailed(ScriptIdentityChanged)) ->
      Conflict("Workflow script changed", error)
    WorkflowFailed(ScriptFailed(ScriptDiverged(_))) ->
      Conflict("Workflow script call changed", error)
    WorkflowFailed(ScriptFailed(_)) -> Failed("Workflow script failed", error)
    WorkflowFailed(WorkflowChanged(_)) ->
      Conflict("Workflow step changed", error)
    WorkflowFailed(WorkflowIncomplete(_)) ->
      Failed("Workflow step incomplete", error)
    WorkflowFailed(WorkflowResultMissing(_)) ->
      Failed("Workflow result removed", error)
    WorkflowFailed(WorkflowUnavailable(_, _)) ->
      Failed("Workflow step unavailable", error)
    ConfigInvalid(InvalidAgentFile(..)) -> Invalid("Invalid agent file", error)
    ConfigInvalid(MissingFrontmatter) ->
      Invalid("Missing skill frontmatter", error)
    ConfigInvalid(UnclosedFrontmatter) ->
      Invalid("Unclosed skill frontmatter", error)
    ConfigInvalid(InvalidSkillHeader) ->
      Invalid("Invalid or unsupported skill header", error)
    ConfigInvalid(DuplicateSkillField) ->
      Invalid("Duplicate skill field", error)
    ConfigInvalid(MissingSkillDocument) -> Invalid("Missing SKILL.md", error)
    ConfigInvalid(NonTextSkillTools) ->
      Invalid("Skill allowed-tools must be text", error)
    ConfigInvalid(MissingSkillName) -> Invalid("Missing skill name", error)
    ConfigInvalid(InvalidSkillDescriptionLength) ->
      Invalid("Skill description must contain 1 to 1024 characters", error)
    ConfigInvalid(NonTextSkillCompatibility) ->
      Invalid("Skill compatibility must be text", error)
    ConfigInvalid(InvalidSkillCompatibilityLength) ->
      Invalid("Skill compatibility exceeds 500 characters", error)
    ConfigInvalid(InvalidSkillSpelling) ->
      Invalid("Invalid skill name spelling", error)
    ConfigInvalid(SkillFolderMismatch) ->
      Invalid("Skill name and folder differ", error)
    ConfigInvalid(InvalidSkillNameLength) ->
      Invalid("Skill name must contain 1 to 64 characters", error)
    ConfigInvalid(NonTextSkillName) -> Invalid("Skill name must be text", error)
    ConfigInvalid(MissingSkillDescription) ->
      Invalid("Missing skill description", error)
    ConfigInvalid(NonTextSkillDescription) ->
      Invalid("Skill description must be text", error)
    ConfigInvalid(InvalidCorrectionCount(_)) ->
      Invalid("Invalid output correction count", error)
    ConfigInvalid(InvalidRestartCount(_)) ->
      Invalid("Invalid runtime restart count", error)
    ConfigInvalid(InvalidRestartPeriod(_)) ->
      Invalid("Invalid runtime restart period", error)
    ConfigInvalid(InvalidPublicationWindow(_)) ->
      Invalid("Publication window must be positive", error)
    ConfigInvalid(InvalidStringBudget(_)) ->
      Invalid("String budget must be positive", error)
    ConfigInvalid(InvalidScriptHeap(_)) ->
      Invalid("Script heap is below the VM minimum", error)
    ConfigInvalid(InvalidScriptDuration(_)) ->
      Invalid(
        "Script duration must be 1 to 4294967295 whole milliseconds",
        error,
      )
    ConfigInvalid(InvalidWorkInterval(_)) ->
      Invalid("Work interval must be 1 to 4294967295 whole milliseconds", error)
    ConfigInvalid(InvalidScriptWork(_)) ->
      Invalid("Script work budget must be positive", error)
    ConfigInvalid(InvalidWarmDuration(_)) ->
      Invalid("Warm duration must be positive", error)
    ConfigInvalid(InvalidRegistryShutdown(_)) ->
      Invalid("Invalid registry shutdown duration", error)
    ConfigInvalid(UnknownSchedule(_)) -> Invalid("Unknown schedule", error)
    ConfigInvalid(DuplicateSchedule(_)) -> Invalid("Ambiguous schedule", error)
    ConfigInvalid(SchedulePrecisionLoss(_)) ->
      Invalid("Schedule would lose precision in PostgreSQL", error)
    ConfigInvalid(ScheduleInvalid(_)) -> Invalid("Invalid schedule", error)
    ConfigInvalid(MissingExecution) ->
      Invalid("Agent needs a model or a stage", error)
    ConfigInvalid(DuplicateAgentName(_)) ->
      Conflict("Duplicate active agent name", error)
    ConfigInvalid(DuplicateProvider(_)) ->
      Conflict("Duplicate provider name", error)
    EmbeddingFailed(_) -> Failed("Incompatible embedding response", error)
    StoredInputInvalid(_) -> Invalid("Invalid stored input", error)
    StoredOutputInvalid(_) -> Invalid("Invalid stored output", error)
    ConfigInvalid(DuplicateReviewPolicy(_)) ->
      Conflict("Duplicate review policy", error)
    ConfigInvalid(DuplicateReviewSchedule(_)) ->
      Conflict("Duplicate review schedule", error)
    ConfigInvalid(InvalidTokenThreshold(_)) ->
      Invalid("Invalid compaction token threshold", error)
    ConfigInvalid(InvalidRecentCount(_)) ->
      Invalid("Invalid protected result count", error)
    ConfigInvalid(InvalidTokenMeasurement(_)) ->
      Invalid("Invalid token measurement", error)
    ConfigInvalid(InvalidCrashThreshold(_)) ->
      Invalid("Invalid run crash threshold", error)
    ConfigInvalid(InvalidReviewCount(_)) ->
      Invalid("Review count must be positive", error)
    ConfigInvalid(InvalidSuccessCount(..)) ->
      Invalid("Invalid success requirement", error)
    ConfigInvalid(InvalidMessageCount(_)) ->
      Invalid("Message count must be positive", error)
    ConfigInvalid(InvalidTreeDepth(_)) ->
      Invalid("Maximum depth must be positive", error)
    ConfigInvalid(InvalidAgentCapacity(_)) ->
      Invalid("Tree capacity must be positive", error)
    ConfigInvalid(InvalidReadCapacity(_)) ->
      Invalid("Read capacity must be positive", error)
    ConfigInvalid(_) -> Invalid("Invalid schema definition", error)
    AnswerInvalid(_) -> Invalid("Invalid schema input", error)
    MessageInvalid(_) -> Invalid("Invalid journal message", error)
    InvalidRule(_, _) -> Invalid("Invalid organization rule", error)
    RuleBindingChanged(_) -> Conflict("Rule registration changed", error)
    RuleScopeMismatch -> Failed("Rule scope mismatch", error)
    RuleNotFound(_) -> NotFound("Organization rule not found", error)
    InvalidHelperId(_) -> Invalid("Invalid helper identifier", error)
    RunNotFound -> NotFound("Run not found", error)
    DecisionNotFound -> NotFound("Decision not found", error)
    OutputPending -> Conflict("Run output pending", error)
    RunFinished(_) -> Conflict("Run already finished", error)
    RunChanged -> Conflict("Run state changed", error)
    TeamChanged -> Conflict("Team state changed", error)
    DecisionClosed(_) -> Conflict("Decision already closed", error)
    DecisionChanged -> Conflict("Decision changed", error)
    MigrationConflict ->
      Conflict("Definition migration conflicted with current state", error)
    RuntimeNotFound -> NotFound("Runtime is not running", error)
    RuntimeStartFailed(_) -> Failed("Cannot start the runtime", error)
    RuntimeStopFailed(_) -> Failed("Cannot stop the runtime", error)
    CrashThresholdReached(_) -> Failed("Run crash threshold reached", error)
    StartRefused(_) -> Failed("Agent start refused", error)
    StartReviewRequired(_) -> Failed("Agent start requires review", error)
    StandInUnavailable -> Failed("Stand-in unavailable", error)
    StandInChanged -> Conflict("Stand-in grant changed", error)
    OwnershipLost -> Conflict("Run ownership changed", error)
    AnswerRefused(_) -> Failed("Decision answer refused", error)
    InvalidStepReply(_) ->
      Invalid("Step reply does not match the request", error)
    EditDoesNotFit(_, _) ->
      Invalid("Edit does not match the recorded step", error)
    BudgetNotSet -> Invalid("Budget not set", error)
    PriceNotSet(_, _) -> Invalid("Price not set", error)
    AmbiguousAgent(_) -> Conflict("Ambiguous agent registration", error)
    UnknownAgent(_) -> Failed("Unknown agent", error)
    UnknownProvider(_) -> Failed("Unknown provider", error)
    CopyFailed(InvalidCopyCommand) ->
      Invalid("Usage: copy --to <migration folder>", error)
    CopyFailed(FutureMigration(_, _)) ->
      Conflict("A migration is dated in the future", error)
    CopyFailed(TimestampInUse(_)) ->
      Conflict("The current migration timestamp is already in use", error)
    CopyFailed(FolderNotRead(_, _)) ->
      Failed("Cannot read the application migration folder", error)
    CopyFailed(PackageNotFound(_)) ->
      Failed("Cannot locate the Dream Agent package", error)
    CopyFailed(SourceNotRead(_, _)) ->
      Failed("Cannot read a packaged migration", error)
    CopyFailed(DestinationNotWritten(_, _)) ->
      Failed("Cannot create the application migration", error)
    IsolationFailed(HiddenProbe) ->
      Failed("Tenant could not read its own probe", error)
    IsolationFailed(ExposedProbe) ->
      Failed("Another tenant could read the probe", error)
    IsolationFailed(InactivePolicy) ->
      Failed("Tenant row security is not enforced", error)
    SchemaOutOfDate(_, _) -> Failed("Storage schema is out of date", error)
    DefinitionUnavailable -> Failed("Definition unavailable", error)
    HistoryDenied(_) -> Failed("History access denied", error)
    AmbiguousToolCalls -> Invalid("Ambiguous tool calls in history", error)
    SubscriberUnavailable -> Unavailable("Subscriber unavailable", error)
    FeedMismatch -> Conflict("Entry belongs to another feed", error)
    ToolBindingMismatch ->
      Conflict("Tool binding does not match this step", error)
    ToolRunnerFailed(_) -> Failed("Tool batch interrupted", error)
    ContentRemoved -> Failed("Content removed", error)
    ModelStepMismatch -> Conflict("Model step does not match its record", error)
    ModelTaskInterrupted -> Unavailable("Model task interrupted", error)
    ModelTaskFailed -> Failed("Model task failed", error)
    ModelStepUnavailable -> Invalid("No model request is pending", error)
    BudgetReached(_, _) -> Failed("Budget reached", error)
    BudgetScopeMismatch -> Failed("Organization budget scope mismatch", error)
    BudgetChanged(_) -> Conflict("Budget changed", error)
    AttemptConflict -> Conflict("Attempt already committed", error)
    AttemptNotFound -> NotFound("No matching model attempt", error)
    ReceiptConflict -> Conflict("Receipt conflicts with dispatch", error)
    InvalidUsage -> Invalid("Invalid usage counts", error)
    ExposureUnbounded -> Failed("Exposure has no trustworthy bound", error)
    LimitReached(_) -> Failed("Execution reached a limit", error)
    RealModelCallRefused -> Failed("Real model call refused", error)
    PlaybackExhausted -> Failed("Recording exhausted", error)
    PlaybackStopped -> Unavailable("Playback stopped", error)
    PlaybackKeyConflict -> Invalid("Protected recording keys collide", error)
    RecordingMismatch(_, _) ->
      Failed("Recording does not match the request", error)
  }
}

/// Describe the category without interpolating private data.
///
/// ### Report the category of a refusal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refusal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{AgentError, agent_error_to_dream_error, format_error}
/// import dream_agent/outcome.{AnswerRefused, WrongOrganization}
/// import dream_errors.{get_kind_name}
/// import gleam/option.{None}
///
/// pub fn refusal() -> #(String, String) {
///   let cause = AgentError(None, None, AnswerRefused(WrongOrganization))
///   let error = agent_error_to_dream_error(cause)
///   #(get_kind_name(error), format_error(cause))
/// }
/// ```
pub fn format_error(error: AgentError) -> String {
  agent_error_to_dream_error(error) |> get_message
}

/// Convert a rejected or crashed check to a terminal guardrail outcome.
/// Preserve all other errors for the caller. Publish only the outcome summary.
///
/// ### Release a checked reply or a safe disposition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/display_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError, handle_tripwire}
/// import dream_agent/event.{type Update, RunFinished, create_checked_text}
/// import dream_agent/outcome.{outcome_to_summary}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn display_reply(
///   agent: Agent(services, input, output),
///   text: String,
/// ) -> Result(Update, Error(AgentError)) {
///   case create_checked_text(agent, text) {
///     Ok(update) -> Ok(update)
///     Error(problem) -> {
///       use outcome <- try(handle_tripwire(problem))
///       Ok(RunFinished(outcome_to_summary(outcome)))
///     }
///   }
/// }
/// ```
pub fn handle_tripwire(
  problem: Error(AgentError),
) -> Result(Outcome, Error(AgentError)) {
  case get_cause(problem).reason {
    GuardrailRejected(name, reason) -> Ok(TrippedGuardrail(name, reason))
    GuardrailCrashed(name, _) ->
      Ok(TrippedGuardrail(name, "Guardrail check failed"))
    _ -> Error(problem)
  }
}

fn provider_failure_to_error(
  error: AgentError,
  failure: ProviderFailure,
) -> Error(AgentError) {
  case failure {
    InvalidRequest(_) -> Invalid("Invalid provider request", error)
    UnexpectedRequest(_) -> Invalid("Unexpected scripted request", error)
    ScriptExhausted -> Failed("Model script exhausted", error)
    ScriptStopped -> Unavailable("Model script stopped", error)
    ProviderMismatch | StateMismatch ->
      Invalid("Provider or context mismatch", error)
    ConnectionFailed(_) | Overloaded ->
      Unavailable("Provider unavailable", error)
    _ -> Failed("Provider request failed", error)
  }
}
