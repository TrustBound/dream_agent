//// Compile the workflow examples as another package would use them.

import dream_agent/agent.{
  type Agent, type AgentBinding, add_publication, add_subscription, agent,
}
import dream_agent/config.{type Branch, type Definition, add_route, add_stage}
import dream_agent/memory.{type Memory, serialize_item}
import dream_agent/topic.{type Topic}
import dream_agent/workflow.{type Voter, Voters, add_map_stage, add_vote_stage}

import proposal.{type Decision, type Design, type Findings, Approve, Escalate}

pub fn main() {
  // Keep the examples type-checked without dispatching anything.
  let _examples = #(
    encode_note,
    initial_stage,
    merge_reports,
    map_reports,
    panel,
    vote,
    publish_result,
    subscribe_to_requests,
    route_request,
  )
  Nil
}

fn review() -> Agent(Nil, String, String) {
  agent(name: "review")
}

fn initial_stage() {
  review()
}

fn merge_reports(
  checks: Agent(Nil, String, List(Findings)),
  merger: AgentBinding(Nil, List(Findings), String),
  codec: Definition(List(Findings), String),
) {
  checks |> add_stage(merger, definition: codec)
}

fn map_reports(
  checks: Agent(Nil, String, List(Findings)),
  worker: AgentBinding(Nil, Findings, Design),
  codec: Definition(Findings, Design),
) {
  checks |> add_map_stage(worker, definition: codec)
}

fn panel(
  first: Voter(Nil, String, Decision, String),
  second: Voter(Nil, String, Decision, String),
) {
  Voters(first, [second])
}

fn vote(member: Voter(Nil, String, Decision, String)) {
  review()
  |> add_vote_stage(Voters(member, []), veto: [Escalate], tie: Escalate)
}

fn publish_result(channel: Topic(String)) {
  review() |> add_publication(to: channel)
}

fn subscribe_to_requests(
  listener: AgentBinding(Nil, String, Decision),
  incoming: Topic(String),
) {
  listener |> add_subscription(to: incoming)
}

fn route_request(
  classifier: AgentBinding(Nil, String, Decision),
  codec: Definition(String, Decision),
  routine: Branch(Nil, String, String),
  escalated: Branch(Nil, String, String),
) {
  review()
  |> add_route(using: classifier, definition: codec, to: fn(decision) {
    case decision {
      Approve -> routine
      Escalate -> escalated
    }
  })
}

fn encode_note(notes: Memory(Nil, String), note: String) -> String {
  serialize_item(notes, note)
}
