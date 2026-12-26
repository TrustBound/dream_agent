//// Run every public suite with native line coverage.

import dream_agent/a2a_test
import dream_agent/access_test
import dream_agent/accounting_test
import dream_agent/admission_test
import dream_agent/agent_test
import dream_agent/anthropic_schema_test
import dream_agent/anthropic_stream_test
import dream_agent/anthropic_test
import dream_agent/application_test
import dream_agent/audit_test
import dream_agent/authorization_guide_test
import dream_agent/authorization_risk_test
import dream_agent/authorization_test
import dream_agent/batch_test
import dream_agent/bedrock_claude_test
import dream_agent/bedrock_embedding_test
import dream_agent/bedrock_provider_test
import dream_agent/bedrock_stream_test
import dream_agent/bedrock_test
import dream_agent/check_test
import dream_agent/command_test
import dream_agent/compaction_test
import dream_agent/config_test
import dream_agent/container_sandbox_test
import dream_agent/decision_test
import dream_agent/delegation_test
import dream_agent/destination_test
import dream_agent/disclosure_test
import dream_agent/document_evidence_test
import dream_agent/driver_test
import dream_agent/egress_test
import dream_agent/embedder_test
import dream_agent/embedding_batch_test
import dream_agent/error_test
import dream_agent/evaluation_test
import dream_agent/event_stream_test
import dream_agent/event_test
import dream_agent/execution_test
import dream_agent/exposure_test
import dream_agent/gate_test
import dream_agent/goal_history_test
import dream_agent/guardrail_test
import dream_agent/handoff_test
import dream_agent/hedge_test
import dream_agent/history_test
import dream_agent/hook_test
import dream_agent/host_sandbox_test
import dream_agent/limit_test
import dream_agent/managed_test
import dream_agent/mcp_content_test
import dream_agent/mcp_input_test
import dream_agent/mcp_task_test
import dream_agent/mcp_test
import dream_agent/memory_stage_test
import dream_agent/memory_test
import dream_agent/message_test
import dream_agent/migration_test
import dream_agent/mock_model_test
import dream_agent/mode_test
import dream_agent/money_test
import dream_agent/oauth_test
import dream_agent/offline_test
import dream_agent/openai_embedding_test
import dream_agent/openai_state_test
import dream_agent/openai_stream_test
import dream_agent/openai_test
import dream_agent/outcome_test
import dream_agent/passage_test
import dream_agent/permission_test
import dream_agent/preflight_test
import dream_agent/procedure_test
import dream_agent/protection_test
import dream_agent/provider_test
import dream_agent/question_test
import dream_agent/rate_test
import dream_agent/recall_test
import dream_agent/recorder_test
import dream_agent/recovery_test
import dream_agent/remote_sandbox_test
import dream_agent/replay_test
import dream_agent/review_test
import dream_agent/rule_test
import dream_agent/runtime_test
import dream_agent/sandbox_test
import dream_agent/schedule_test
import dream_agent/schema_test.{reading}
import dream_agent/scripted_loop_test
import dream_agent/sharing_test
import dream_agent/skill_test
import dream_agent/stdio_test
import dream_agent/store/files_test
import dream_agent/store/in_memory_test
import dream_agent/store/postgres_test
import dream_agent/subagent_test
import dream_agent/summary_test
import dream_agent/suspension_test
import dream_agent/team_test
import dream_agent/timer_test
import dream_agent/tool_search_test
import dream_agent/tool_test
import dream_agent/topic_test
import dream_agent/trace_test
import dream_agent/transition_test
import dream_agent/turn_test
import dream_agent/update_test
import dream_agent/usage_test
import dream_agent/wakeup_test
import dream_agent/worker_test
import dream_agent/workflow_test
import dream_agent/workspace_test
import dream_test/coverage.{json_path, minimum_percent, show_missing}
import dream_test/reporters/bdd
import dream_test/runner.{exit_on_failure, results_reporters, run}

pub fn main() {
  runner.new([
    agent_test.tests(),
    application_test.tests(),
    anthropic_test.tests(),
    anthropic_stream_test.tests(),
    anthropic_schema_test.tests(),
    check_test.tests(),
    config_test.tests(),
    embedder_test.tests(),
    embedding_batch_test.tests(),
    error_test.tests(),
    evaluation_test.tests(),
    execution_test.tests(),
    command_test.tests(),
    outcome_test.tests(),
    openai_embedding_test.tests(),
    openai_test.tests(),
    openai_stream_test.tests(),
    openai_state_test.tests(),
    permission_test.tests(),
    admission_test.tests(),
    access_test.tests(),
    accounting_test.tests(),
    exposure_test.tests(),
    decision_test.tests(),
    review_test.tests(),
    delegation_test.tests(),
    driver_test.tests(),
    egress_test.tests(),
    hedge_test.tests(),
    audit_test.tests(),
    authorization_guide_test.tests(),
    authorization_risk_test.tests(),
    authorization_test.tests(),
    batch_test.tests(),
    event_test.tests(),
    preflight_test.tests(),
    procedure_test.tests(),
    protection_test.tests(),
    provider_test.tests(),
    event_stream_test.tests(),
    gate_test.tests(),
    guardrail_test.tests(),
    handoff_test.tests(),
    history_test.tests(),
    subagent_test.tests(),
    team_test.tests(),
    summary_test.tests(),
    bedrock_embedding_test.tests(),
    bedrock_test.tests(),
    bedrock_stream_test.tests(),
    bedrock_provider_test.tests(),
    bedrock_claude_test.tests(),
    compaction_test.tests(),
    limit_test.tests(),
    managed_test.tests(),
    a2a_test.tests(),
    mcp_content_test.tests(),
    mcp_input_test.tests(),
    mcp_task_test.tests(),
    mcp_test.tests(),
    oauth_test.tests(),
    stdio_test.tests(),
    files_test.tests(),
    memory_test.tests(),
    goal_history_test.tests(),
    document_evidence_test.tests(),
    passage_test.tests(),
    memory_stage_test.tests(),
    recall_test.tests(),
    message_test.tests(),
    mode_test.tests(),
    migration_test.tests(),
    in_memory_test.tests(),
    postgres_test.tests(),
    mock_model_test.tests(),
    money_test.tests(),
    question_test.tests(),
    offline_test.tests(),
    rate_test.tests(),
    recorder_test.tests(),
    recovery_test.tests(),
    replay_test.tests(),
    rule_test.tests(),
    runtime_test.tests(),
    sandbox_test.tests(),
    workspace_test.tests(),
    container_sandbox_test.tests(),
    host_sandbox_test.tests(),
    remote_sandbox_test.tests(),
    schema_test.tests(),
    reading(),
    scripted_loop_test.tests(),
    sharing_test.tests(),
    skill_test.tests(),
    suspension_test.tests(),
    schedule_test.tests(),
    timer_test.tests(),
    tool_test.tests(),
    tool_search_test.tests(),
    destination_test.tests(),
    disclosure_test.tests(),
    topic_test.tests(),
    hook_test.tests(),
    trace_test.tests(),
    transition_test.tests(),
    turn_test.tests(),
    update_test.tests(),
    usage_test.tests(),
    wakeup_test.tests(),
    worker_test.tests(),
    workflow_test.tests(),
  ])
  |> results_reporters([bdd.new()])
  |> runner.coverage(
    coverage.new()
    |> show_missing()
    |> minimum_percent(100.0)
    |> json_path("build/coverage/coverage.json"),
  )
  |> exit_on_failure()
  |> run()
}
