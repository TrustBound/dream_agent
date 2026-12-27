WITH selected AS (
 SELECT ROW('red',pg_temp.id(99600),pg_temp.id(99603),1,pg_temp.id(99602),pg_temp.id(99631),
 pg_temp.id(99636),ROW('red',pg_temp.id(99606),pg_temp.id(99607),pg_temp.id(99604))::agent_action_revisions,
 'fresh_review',pg_temp.id(99608),'wire')::agent_approved_dispatch AS request
), checked AS (
 SELECT request,ROW(pg_current_xact_id(),request,pg_temp.id(99637),true)::agent_dispatch_authority AS proof
 FROM selected
)
SELECT (CASE WHEN :policy THEN agent_start_policy_attempt(request,proof,
 ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,ARRAY['support_lead'],
 pg_temp.id(99646),pg_temp.id(99632),ROW(pg_temp.id(99631),pg_temp.id(99632),pg_temp.id(99606),
 pg_temp.id(99607),'approved',NULL,NULL)::agent_reviewed_answer,'case','v1',pg_temp.id(99645),
 'review_satisfied','allow')::agent_answer_authority)
 ELSE agent_start_approved_attempt(request,proof) END).action_ref FROM checked;
