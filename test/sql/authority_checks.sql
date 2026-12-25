SELECT pg_temp.verify((pg_temp.check_escalation('sam',9606,9609,'allow_prior_view',74002)).refusal='role_missing',
  'revocation wins before the blocked authority read even with the prior view policy');
SELECT pg_temp.verify((pg_temp.check_escalation('sam',9606,9609,'allow',74003)).refusal='role_missing',
  'revocation wins before current-only policy as well');
UPDATE fixture_reviewers SET roles=ARRAY['manager'] WHERE organization='red' AND reviewer='sam';
SELECT pg_temp.verify((pg_temp.check_escalation('lee',9606,9609,'allow_prior_view',74004)).refusal='not_assignee',
  'formerly assigned reviewer cannot answer even with the new role');
SELECT pg_temp.verify((pg_temp.check_escalation('sam',9606,9608,'allow_prior_view',74005)).refusal='changed',
  'current authority never extends to another revision');
SELECT pg_temp.verify((pg_temp.check_escalation('sam',9606,9609,'allow',74006)).refusal='changed',
  'current-only policy requires reconfirmation');
SAVEPOINT current_screen;
SELECT pg_temp.verify((pg_temp.check_escalation('sam',9651,9609,'allow',74007)).action='closed',
  'the eligible reviewer reconfirms the current view');
ROLLBACK TO current_screen;
SELECT pg_temp.verify((pg_temp.check_escalation('sam',9606,9609,'allow_prior_view',74008)).action='closed',
  'explicit policy accepts an earlier screen for a still eligible reviewer');
SELECT pg_temp.verify((SELECT (fact).reviewed_version=pg_temp.id(9606) AND (fact).effective_version=pg_temp.id(9651)
  AND requested_details=pg_temp.id(9610) AND effective_details=pg_temp.id(9610)
  FROM agent_load_approval_history('red',pg_temp.id(9605)) WHERE (fact).id=pg_temp.id(74008))
  AND (SELECT count(*)=1 AND bool_and(trigger_id=pg_temp.id(74008)) FROM agent_wakeups
    WHERE target_id=pg_temp.id(9600)),'one wake and both versions on the unchanged action');
ROLLBACK;
