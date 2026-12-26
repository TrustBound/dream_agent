import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{type ToolRevision}
import dream_agent/mcp_input.{type InputKey, type TaskOffer}
import dream_agent/mcp_task.{
  type Poll, type PollReply, type Polling, type TaskJournal, type TaskReceipt,
  type TaskRecovery, load_task, save_task, save_task_poll, start_task_poll,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn record_handle(
  offer: TaskOffer,
  store: TaskJournal,
  policy: Polling,
  at: Timestamp,
) -> Result(TaskReceipt, Error(AgentError)) {
  save_task(offer, store, polling: policy, received_at: at)
}

pub fn recover_work(
  key: InputKey,
  store: TaskJournal,
) -> Result(TaskRecovery, Error(AgentError)) {
  load_task(key, store)
}

pub fn check_state(
  key: InputKey,
  connection: ToolRevision,
  store: TaskJournal,
  id: RpcId,
) -> Result(Poll, Error(AgentError)) {
  start_task_poll(key, connection, store, id:)
}

pub fn record_progress(
  reply: PollReply,
  store: TaskJournal,
  policy: Polling,
  at: Timestamp,
) -> Result(TaskReceipt, Error(AgentError)) {
  save_task_poll(reply, store, polling: policy, received_at: at)
}
