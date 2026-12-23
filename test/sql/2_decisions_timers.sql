-- The first migration fixture left a red root and child and a separate blue tree.
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_decisions,
  agent_decision_records, agent_timers, agent_action_revisions TO fixture_writer;
SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[2],
                      'decision schema version');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_action_revisions (organization, action_ref, revision, details_ref)
  VALUES ('red', pg_temp.id(200), pg_temp.id(201), pg_temp.id(202));
INSERT INTO agent_decisions (organization, id, run_id, root_run_id, call_id, version,
  action_ref, revision, kind, asked_by, asked_by_refs, subject_ref,
  answered_by_role, assigned_to, timeline_ref, status)
  VALUES ('red', pg_temp.id(210), pg_temp.id(11), pg_temp.id(10), 'proposal', pg_temp.id(211),
    pg_temp.id(200), pg_temp.id(201), 'approval', 'helper', ARRAY[pg_temp.id(70)],
    pg_temp.id(212), 'editor', 'lee', pg_temp.id(213), 'open');
INSERT INTO agent_decision_records (organization, id, decision_id, action, actor,
  effective_version, position)
  VALUES ('red', pg_temp.id(214), pg_temp.id(210), 'opened', 'helper', pg_temp.id(211), 1);
INSERT INTO agent_timers (organization, id, run_id, decision_id, decision_version,
  action, fire_at)
  VALUES ('red', pg_temp.id(215), pg_temp.id(11), pg_temp.id(210), pg_temp.id(211),
    'remind', '2026-12-02 09:00:00+00');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT d.version = t.decision_version AND d.status = 'open'
    AND d.answered_by_role = 'editor' AND d.assigned_to = 'lee' AND d.root_run_id = pg_temp.id(10)
    AND r.details_ref = pg_temp.id(202) AND d.asked_by_refs = ARRAY[pg_temp.id(70)]
    AND t.action = 'remind' AND t.fire_at = '2026-12-02 09:00:00+00' AND t.fired_at IS NULL
    FROM agent_decisions d JOIN agent_timers t ON (d.organization,d.id) = (t.organization,t.decision_id)
    JOIN agent_action_revisions r ON (d.organization,d.action_ref,d.revision) = (r.organization,r.action_ref,r.revision)
    WHERE d.organization = 'red' AND d.id = pg_temp.id(210)), 'pending assignment, action, timer');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET review_policy_ref = 'review',
    review_policy_version = 'v1' WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET answered_by_role = NULL
    WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET answered_by_role = NULL,
    review_policy_ref = 'review' WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET revision = NULL
    WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_timers SET run_id = pg_temp.id(10)
    WHERE id = pg_temp.id(215)$q$, '23503');
  PERFORM pg_temp.reject($q$UPDATE agent_timers SET decision_version = NULL
    WHERE id = pg_temp.id(215)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET root_run_id = pg_temp.id(12)
    WHERE id = pg_temp.id(210)$q$, '23503');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET status = 'closed'
    WHERE id = pg_temp.id(210)$q$, '23514');
END
$test$;
UPDATE agent_decisions SET status = 'closed', outcome = 'approved',
  closed_at = now(), closed_by = 'lee'
  WHERE organization = 'red' AND id = pg_temp.id(210) AND version = pg_temp.id(211);
INSERT INTO agent_decision_records (organization, id, decision_id, action, actor,
  reviewed_version, effective_version, position)
  VALUES ('red', pg_temp.id(216), pg_temp.id(210), 'closed', 'lee', pg_temp.id(211), pg_temp.id(211), 2);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_action_revisions (organization, action_ref, revision, details_ref)
  VALUES ('red', pg_temp.id(200), pg_temp.id(221), pg_temp.id(222));
INSERT INTO agent_decisions (organization, id, run_id, root_run_id, version,
  action_ref, revision, kind, asked_by, asked_by_refs, subject_ref,
  review_policy_ref, review_policy_version, timeline_ref, status)
  VALUES ('red', pg_temp.id(230), pg_temp.id(11), pg_temp.id(10), pg_temp.id(231),
    pg_temp.id(200), pg_temp.id(221), 'approval', 'helper', ARRAY[pg_temp.id(70)],
    pg_temp.id(232), 'editorial', 'v2', pg_temp.id(233), 'open');
INSERT INTO agent_decision_records (organization, id, decision_id, action, actor,
  review_policy_ref, review_policy_version, review_evidence_ref, reviewed_version,
  effective_version, position)
  VALUES ('red', pg_temp.id(234), pg_temp.id(230), 'refused', 'kim', 'editorial',
    'v2', pg_temp.id(235), pg_temp.id(231), pg_temp.id(231), 1);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT array_agg(status ORDER BY revision)
    FROM agent_decisions WHERE organization = 'red' AND action_ref = pg_temp.id(200))
    = ARRAY['closed', 'open'], 'new revision does not inherit approval');
  PERFORM pg_temp.verify((SELECT array_agg(action ORDER BY position)
    FROM agent_decision_records WHERE organization = 'red' AND decision_id = pg_temp.id(210))
    = ARRAY['opened','closed'], 'ordered original history');
  PERFORM pg_temp.verify((SELECT d.review_policy_ref = 'editorial' AND d.review_policy_version = 'v2'
    AND h.review_evidence_ref = pg_temp.id(235) AND h.effective_version = d.version
    AND d.assigned_to IS NULL AND d.answered_by_role IS NULL
    FROM agent_decisions d JOIN agent_decision_records h
      ON (d.organization, d.id) = (h.organization, h.decision_id)
    WHERE d.organization = 'red' AND d.id = pg_temp.id(230)), 'harness policy and evidence reference');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_timers
    WHERE organization = 'red' AND decision_id = pg_temp.id(230)), 'no implicit timer');
  PERFORM pg_temp.reject($q$UPDATE agent_decisions SET revision = pg_temp.id(221)
    WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$DELETE FROM agent_decisions WHERE id = pg_temp.id(210)$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_action_revisions SET details_ref = pg_temp.id(222)
    WHERE revision = pg_temp.id(201)$q$, '23514');
  PERFORM pg_temp.reject('DELETE FROM agent_decision_records', '23514');
  PERFORM pg_temp.reject('TRUNCATE agent_decision_records', '23514');
  PERFORM pg_temp.reject($q$INSERT INTO agent_decision_records
    (id,organization,decision_id,action,actor,effective_version,position)
    VALUES (pg_temp.id(236),'red',pg_temp.id(210),'closed','lee',pg_temp.id(211),2)$q$, '23505');
END
$test$;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
DO $test$
BEGIN
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_decisions), 'foreign decisions');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_timers), 'foreign timers');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_action_revisions), 'foreign actions');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_decision_records), 'foreign history');
  PERFORM pg_temp.reject($q$INSERT INTO agent_timers
    (id,organization,decision_id,decision_version,action,fire_at)
    VALUES (pg_temp.id(250),'blue',pg_temp.id(210),pg_temp.id(211),'remind',now())$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_decision_records
    (id,organization,decision_id,action,actor,effective_version,position)
    VALUES (pg_temp.id(251),'blue',pg_temp.id(210),'closed','lee',pg_temp.id(211),3)$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,
    action_ref,revision,kind,asked_by,asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
    VALUES ('blue',pg_temp.id(252),pg_temp.id(20),pg_temp.id(20),pg_temp.id(253),
      pg_temp.id(200),pg_temp.id(201),'approval','other','{}',pg_temp.id(254),'editor',pg_temp.id(255),'open')$q$, '23503');
END
$test$;
-- Scheduling before creation of a run needs no fabricated decision or principal.
INSERT INTO agent_timers (id,organization,action,fire_at)
  VALUES (pg_temp.id(256),'blue','wake_run','2026-12-02 09:00:00+00');
COMMIT;
RESET ROLE;
\echo 'Verified decision revisions, policy references, immutable closures, linked timers and tenant scope'
