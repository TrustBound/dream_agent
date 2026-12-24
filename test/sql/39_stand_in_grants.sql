SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[39],
  'stand-in schema version');
SELECT pg_temp.verify(row_security_active('agent_stand_in_grants'),
  'stand-in grants enforce row security on the table owner');
GRANT SELECT,INSERT,UPDATE(withdrawn_at,withdrawn_event) ON agent_stand_in_grants TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;

CREATE FUNCTION pg_temp.stand_in(label text) RETURNS agent_stand_in_key LANGUAGE sql AS $$
  SELECT ROW('red',label,'dana',pg_temp.id(29000))::agent_stand_in_key
$$;
CREATE FUNCTION pg_temp.issue(label text) RETURNS agent_stand_in_change LANGUAGE sql AS $$
  SELECT ROW('grant',pg_temp.stand_in(label),'infinity')::agent_stand_in_change
$$;
CREATE FUNCTION pg_temp.withdraw(label text) RETURNS agent_stand_in_change LANGUAGE sql AS $$
  SELECT ROW('withdraw',pg_temp.stand_in(label),NULL)::agent_stand_in_change
$$;
CREATE FUNCTION pg_temp.consent(change agent_stand_in_change) RETURNS agent_stand_in_authority
LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),'dana',change,'allow',pg_temp.id(29001))::agent_stand_in_authority
$$;
CREATE FUNCTION pg_temp.apply_consent(change agent_stand_in_change,event_id integer)
RETURNS agent_stand_in_grants LANGUAGE sql AS $$
  SELECT agent_apply_stand_in(change,pg_temp.consent(change),pg_temp.id(event_id))
$$;

SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(pg_temp.issue('calendar'),29002)$q$,'42501');
BEGIN;
SELECT agent_use_organization('red');
CREATE TEMP TABLE saved_consent AS SELECT pg_temp.consent(pg_temp.issue('calendar')) AS basis;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_apply_stand_in(pg_temp.issue('calendar'),basis,pg_temp.id(29002))
  FROM saved_consent$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_stand_in(pg_temp.issue('calendar'),
  ROW(pg_current_xact_id(),'lee',pg_temp.issue('calendar'),'allow',pg_temp.id(29001)),pg_temp.id(29002))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_stand_in(pg_temp.issue('calendar'),
  ROW(pg_current_xact_id(),'dana',pg_temp.issue('calendar'),'deny',pg_temp.id(29001)),pg_temp.id(29002))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_stand_in(pg_temp.issue('calendar'),
  pg_temp.consent(pg_temp.issue('other')),pg_temp.id(29002))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_apply_stand_in(pg_temp.issue('calendar'),
  pg_temp.consent(ROW('grant',pg_temp.stand_in('calendar'),now())),pg_temp.id(29002))$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(ROW('grant',pg_temp.stand_in('calendar'),NULL),29002)$q$,'22023');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(ROW('other',pg_temp.stand_in('calendar'),NULL),29002)$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(pg_temp.stand_in('calendar'))$q$,'42501');
SELECT pg_temp.verify((pg_temp.apply_consent(pg_temp.issue('calendar'),29002)).owner_id='dana',
  'record consent from the authenticated owner');
SELECT pg_temp.verify((agent_require_stand_in(pg_temp.stand_in('calendar'))).agent_ref=pg_temp.id(29000),
  'an exact live grant is usable in its tenant');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(ROW('red','calendar','lee',pg_temp.id(29000)))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(ROW('red','calendar','dana',pg_temp.id(29009)))$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(
  ROW('withdraw',ROW('red','calendar','dana',pg_temp.id(29009))::agent_stand_in_key,NULL),29003)$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(pg_temp.withdraw('calendar'),29002)$q$,'23505');
SELECT pg_temp.verify((agent_require_stand_in(pg_temp.stand_in('calendar'))).withdrawn_at IS NULL,
  'a failed audit insert leaves consent intact');
SAVEPOINT temporary_withdrawal;
SELECT pg_temp.apply_consent(pg_temp.withdraw('calendar'),29003);
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(pg_temp.stand_in('calendar'))$q$,'42501');
ROLLBACK TO temporary_withdrawal;
SELECT pg_temp.verify((agent_require_stand_in(pg_temp.stand_in('calendar'))).withdrawn_at IS NULL
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(29003)),'withdrawal and audit roll back together');
SELECT pg_temp.apply_consent(pg_temp.withdraw('calendar'),29003);
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(pg_temp.issue('calendar'),29004)$q$,'23505');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(pg_temp.withdraw('calendar'),29004)$q$,'42501');
SELECT pg_temp.apply_consent(ROW('grant',pg_temp.stand_in('expired'),transaction_timestamp()),29004);
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(pg_temp.stand_in('expired'))$q$,'42501');
SELECT pg_temp.apply_consent(pg_temp.issue('use-first'),29005);
SELECT pg_temp.apply_consent(pg_temp.issue('withdraw-first'),29006);
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_stand_in_grants),'red consent is invisible to blue');
SELECT pg_temp.reject($q$SELECT pg_temp.apply_consent(pg_temp.issue('blue'),29007)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_require_stand_in(pg_temp.stand_in('use-first'))$q$,'42501');
SELECT pg_temp.apply_consent(ROW('grant',
  ROW('blue','calendar','dana',pg_temp.id(29000))::agent_stand_in_key,'infinity'),29007);
COMMIT;
RESET ROLE;
