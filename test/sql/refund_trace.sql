SELECT r.outcome->>'status',a.overall,
 (SELECT string_agg(result::text,',' ORDER BY requirement_ref) FROM agent_requirement_results q
   WHERE q.assessment_id=a.id),d.action_ref,e.receipt_ref
FROM agent_runs r
JOIN agent_assessment_runs ar ON ar.run_id=r.id AND ar.organization=r.organization
JOIN agent_assessments a ON a.id=ar.assessment_id AND a.goal_ref=r.goal_ref
JOIN agent_action_attempts d ON d.run_id=r.id AND d.sequence=2
JOIN agent_dispatch_approvals b ON b.attempt_id=d.attempt_id
JOIN agent_decision_records c ON c.decision_id=b.decision_id AND c.position=b.position
JOIN agent_action_evidence e ON e.action_ref=d.action_ref AND e.revision=d.revision
WHERE r.id=pg_temp.id(99600) AND c.actor='lee' AND c.action='closed' AND c.requested_revision=d.revision
 AND b.authority_ref=pg_temp.id(99637) AND e.evidence_ref=ANY(a.evidence_refs)
 AND EXISTS(SELECT FROM agent_decision_records denied WHERE denied.decision_id=c.decision_id
   AND denied.actor='customer' AND denied.refusal=
     CASE WHEN :policy THEN 'review_unresolved' ELSE 'role_missing' END)
 AND CASE WHEN :policy THEN c.review_policy_ref='case' AND c.review_policy_version='v1'
   AND c.review_evidence_ref=pg_temp.id(99645) AND EXISTS(
    SELECT FROM agent_dispatch_reviews v WHERE v.attempt_id=d.attempt_id AND v.decision_id=c.decision_id
     AND v.position=c.position AND v.review_evidence_ref=c.review_evidence_ref AND v.authority_ref=pg_temp.id(99646))
 ELSE c.review_policy_ref IS NULL AND c.review_evidence_ref IS NULL AND NOT EXISTS(
    SELECT FROM agent_dispatch_reviews v WHERE v.attempt_id=d.attempt_id) END
 AND EXISTS(SELECT FROM agent_audit WHERE run_id=r.id AND event='ownership.rejected' AND outcome='stale')
 AND EXISTS(SELECT FROM agent_feed_entries WHERE run_id=r.id AND visibility='public'
   AND payload_ref=pg_temp.id(99638) AND event='checked');
