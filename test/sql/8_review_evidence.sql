GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_review_evidence TO fixture_writer;
SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[8],
                      'review evidence schema version');
RESET ROLE;

CREATE FUNCTION pg_temp.register_review(tenant text, evidence integer, decision integer,
  reviewed integer, policy_version text, revision integer) RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_review_evidence (organization, id, decision_id, reviewed_version,
     review_policy_ref, review_policy_version, action_ref, revision)
  VALUES (tenant, pg_temp.id(evidence), pg_temp.id(decision), pg_temp.id(reviewed),
          'editorial', policy_version, pg_temp.id(200), pg_temp.id(revision))
$$;

CREATE FUNCTION pg_temp.append_review(tenant text, decision integer, reviewed integer,
  effective integer, policy_version text, evidence integer) RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_decision_records (organization, id, decision_id, action, actor,
    review_policy_ref, review_policy_version, review_evidence_ref, reviewed_version,
    effective_version, position)
  VALUES (tenant, pg_temp.id(decision + 1000), pg_temp.id(decision), 'refused', 'kim',
          'editorial', policy_version, pg_temp.id(evidence), pg_temp.id(reviewed),
          pg_temp.id(effective), 2)
$$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT d.answered_by_role = 'editor' AND d.assigned_to = 'lee'
  AND d.version = pg_temp.id(211) AND d.closed_by = 'lee' AND t.decision_version = d.version
  AND t.fire_at = '2026-12-02 09:00:00+00' AND t.fired_at IS NULL
  FROM agent_decisions d JOIN agent_timers t ON (d.organization,d.id) = (t.organization,t.decision_id)
  WHERE d.organization = 'red' AND d.id = pg_temp.id(210) AND t.id = pg_temp.id(215)),
  'role assignment, original decision version and timer survive upgrade');
SELECT pg_temp.verify((SELECT array_agg(action ORDER BY position)
  FROM agent_decision_records WHERE organization = 'red' AND decision_id = pg_temp.id(210))
  = ARRAY['opened','closed'], 'role history preserved');
SELECT pg_temp.verify((SELECT review_evidence_ref = pg_temp.id(235) AND action_snapshot_recorded IS NULL
  FROM agent_decision_records WHERE organization = 'red' AND id = pg_temp.id(234))
  AND NOT EXISTS (SELECT FROM agent_review_evidence), 'earlier evidence kept without guessing a binding');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',235,230,231,'v2',221)$q$, '23505');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,231,231,'v2',235)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',900,230,231,'v2',201)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',900,230,231,'v1',221)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',900,210,211,'v2',201)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',900,230,211,'v2',221)$q$, '23503');
SELECT pg_temp.register_review('red',900,230,231,'v2',221);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.reject('DELETE FROM agent_review_evidence', '23514');
SELECT pg_temp.reject('UPDATE agent_review_evidence SET revision = pg_temp.id(201)', '23514');
SELECT pg_temp.reject('TRUNCATE agent_review_evidence', '23514');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,231,231,'v1',900)$q$, '23514');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,912,231,'v2',900)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,NULL,231,'v2',900)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,231,912,'v2',900)$q$, '23514');

-- The evidence was valid when registered. A changed decision must not inherit it.
UPDATE agent_decisions SET revision = pg_temp.id(201), version = pg_temp.id(912)
  WHERE organization = 'red' AND id = pg_temp.id(230);
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,231,912,'v2',900)$q$, '23503');
UPDATE agent_decisions SET revision = pg_temp.id(221), review_policy_version = 'v3'
  WHERE organization = 'red' AND id = pg_temp.id(230);
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',230,231,912,'v3',900)$q$, '23503');
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
-- An empty timeline has a stored reference but no entries or timer.
INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,action_ref,revision,
  kind,asked_by,asked_by_refs,subject_ref,review_policy_ref,review_policy_version,timeline_ref,status)
  VALUES ('red',pg_temp.id(920),pg_temp.id(11),pg_temp.id(10),pg_temp.id(231),
    pg_temp.id(200),pg_temp.id(221),'approval','helper',ARRAY[pg_temp.id(70)],pg_temp.id(921),
    'editorial','v2',pg_temp.id(922),'open');
SELECT pg_temp.reject($q$INSERT INTO agent_decision_records
  (organization,id,decision_id,action,actor,effective_version,position)
  VALUES ('red',pg_temp.id(923),pg_temp.id(920),'opened','helper',pg_temp.id(231),1)$q$, '23514');
SELECT pg_temp.reject($q$INSERT INTO agent_decision_records
  (organization,id,decision_id,action,actor,review_policy_ref,review_policy_version,effective_version,
   position,effective_action_ref,effective_revision)
  VALUES ('red',pg_temp.id(923),pg_temp.id(920),'opened','helper','editorial','v2',pg_temp.id(231),
          1,pg_temp.id(200),pg_temp.id(201))$q$, '23514');
INSERT INTO agent_decision_records (organization,id,decision_id,action,actor,
  review_policy_ref,review_policy_version,effective_version,position)
  VALUES ('red',pg_temp.id(923),pg_temp.id(920),'opened','helper','editorial','v2',pg_temp.id(231),1);
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',920,231,231,'v2',900)$q$, '23503');
SELECT pg_temp.verify((SELECT action_snapshot_recorded AND effective_action_ref = pg_temp.id(200)
    AND effective_revision = pg_temp.id(221) FROM agent_decision_records
    WHERE organization = 'red' AND id = pg_temp.id(923)), 'record the action at opening');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_timers WHERE organization = 'red'
  AND decision_id = pg_temp.id(920)), 'policy without timeline entries creates no timer');

-- Never confuse another version of this decision with another action.
SAVEPOINT before_revision;
UPDATE agent_decisions SET version = pg_temp.id(924), revision = pg_temp.id(201)
  WHERE organization = 'red' AND id = pg_temp.id(920);
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('red',925,920,231,'v2',201)$q$, '23503');
ROLLBACK TO before_revision;
UPDATE agent_decisions SET version = pg_temp.id(924)
  WHERE organization = 'red' AND id = pg_temp.id(920);
SELECT pg_temp.register_review('red',925,920,231,'v2',221);
SELECT pg_temp.verify((SELECT reviewed_version = pg_temp.id(231) AND revision = pg_temp.id(221)
   FROM agent_review_evidence WHERE organization = 'red' AND id = pg_temp.id(925)),
   'an earlier view can still identify the same action');
ROLLBACK TO before_revision;

-- Recording a refusal can preserve an older reviewed version without approving anything.
UPDATE agent_decisions SET version = pg_temp.id(912)
  WHERE organization = 'red' AND id = pg_temp.id(230);
SELECT pg_temp.append_review('red',230,231,912,'v2',900);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT d.status = 'open' AND r.action = 'refused'
  AND e.reviewed_version = r.reviewed_version AND r.reviewed_version = pg_temp.id(231)
  AND r.effective_version = pg_temp.id(912) AND e.action_ref = d.action_ref AND e.revision = d.revision
  AND r.review_policy_ref = e.review_policy_ref AND r.review_policy_version = e.review_policy_version
  FROM agent_decision_records r JOIN agent_review_evidence e
    ON (e.organization,e.id,e.decision_id) = (r.organization,r.review_evidence_ref,r.decision_id)
  JOIN agent_decisions d ON (d.organization,d.id) = (e.organization,e.decision_id)
  WHERE r.organization = 'red' AND r.decision_id = pg_temp.id(230) AND r.position = 2),
  'exact evidence, distinct reviewed and effective versions and refusal survive commit');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_review_evidence), 'no foreign evidence');
INSERT INTO agent_action_revisions (organization,action_ref,revision,details_ref)
  VALUES ('blue',pg_temp.id(200),pg_temp.id(221),pg_temp.id(932));
INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,action_ref,revision,
  kind,asked_by,asked_by_refs,subject_ref,review_policy_ref,review_policy_version,timeline_ref,status)
  VALUES ('blue',pg_temp.id(930),pg_temp.id(20),pg_temp.id(20),pg_temp.id(231),
    pg_temp.id(200),pg_temp.id(221),'approval','helper',ARRAY[pg_temp.id(70)],pg_temp.id(931),
    'editorial','v2',pg_temp.id(933),'open');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('blue',934,230,231,'v2',221)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('blue',930,231,231,'v2',900)$q$, '23503');
SELECT pg_temp.register_review('blue',934,930,231,'v2',221);
SELECT pg_temp.append_review('blue',930,231,231,'v2',934);
COMMIT;
RESET ROLE;

BEGIN;
GRANT SELECT, INSERT, UPDATE ON agent_decisions, agent_review_evidence, agent_decision_records TO agent_runtime;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(organization ORDER BY organization)
  FROM agent_review_evidence) = ARRAY['blue','red'], 'runtime sees both organizations');
SELECT pg_temp.reject($q$SELECT pg_temp.register_review('blue',935,230,231,'v2',221)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('red',920,231,231,'v2',934)$q$, '23503');
SELECT pg_temp.reject($q$SELECT pg_temp.append_review('blue',920,231,231,'v2',934)$q$, '23503');
ROLLBACK;
\echo 'Verified versioned review evidence, exact action scope, role history and timer preservation'
