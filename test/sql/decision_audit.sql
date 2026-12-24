-- Trusted adapter fixture. The caller identity is resolved by the host.
-- Read grants, rule snapshots and removable content belong to that host.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
CREATE TEMPORARY TABLE audit_readers(
  organization text, person text, decision_id uuid, PRIMARY KEY(organization,person,decision_id)
);
CREATE TEMPORARY TABLE access_history(
  organization text, authority_ref uuid, event_id uuid, rule_snapshot uuid, rule_name text,
  detail_id uuid, PRIMARY KEY(organization,authority_ref,event_id)
);
CREATE TEMPORARY TABLE private_details(
  organization text, id uuid, body text, PRIMARY KEY(organization,id)
);
INSERT INTO audit_readers VALUES('red','pat',pg_temp.id(9305));
INSERT INTO access_history VALUES
  ('red',pg_temp.id(9318),pg_temp.id(9320),pg_temp.id(11003),'review previous revision',NULL),
  ('red',pg_temp.id(9318),pg_temp.id(9325),
  pg_temp.id(11001),'review expenditure',pg_temp.id(11002));
INSERT INTO private_details VALUES('red',pg_temp.id(11002),'private review notes');

CREATE FUNCTION pg_temp.read_decision_audit(tenant text,reader text,decision_key uuid)
RETURNS TABLE(
  permitted boolean, event_id uuid, event_position bigint, actor text, event text, outcome text,
  action_ref uuid, revision uuid, requested_action_ref uuid, requested_revision uuid,
  rule_snapshot uuid, rule_name text, detail_id uuid, body text
) LANGUAGE sql STABLE AS $body$
  -- Preserve the distinction between a refused request and an empty history.
  WITH permission AS (
    SELECT EXISTS(
      SELECT FROM audit_readers p
        WHERE tenant=current_setting('dream_agent.organization')
          AND (p.organization,p.person,p.decision_id)=(tenant,reader,decision_key)
    ) AS allowed
  )
  SELECT p.allowed,events.* FROM permission p
  LEFT JOIN LATERAL (
    SELECT a.id,h.position,a.actor,a.event,a.outcome,h.effective_action_ref,h.effective_revision,
           h.requested_action_ref,h.requested_revision,s.rule_snapshot,s.rule_name,s.detail_id,c.body
    FROM agent_decision_records h
    JOIN agent_decisions d ON (d.organization,d.id)=(h.organization,h.decision_id)
    JOIN agent_audit a ON (a.organization,a.run_id,a.id)=(d.organization,d.run_id,h.id)
    LEFT JOIN access_history s ON (s.organization,s.authority_ref,s.event_id)=
      (h.organization,h.authority_ref,h.id)
    LEFT JOIN private_details c ON (c.organization,c.id)=(s.organization,s.detail_id)
    WHERE p.allowed AND (h.organization,h.decision_id)=(tenant,decision_key)
  ) events ON true ORDER BY events.position
$body$;
SELECT pg_temp.verify((SELECT permitted AND body='private review notes'
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305)) WHERE event_id=pg_temp.id(9325)),
  'the authorized reader receives the requested record and its available body');
SELECT pg_temp.verify((SELECT NOT permitted AND event_id IS NULL AND body IS NULL
    FROM pg_temp.read_decision_audit('red','lee',pg_temp.id(9305))),
  'answering a decision grants no audit access');
SELECT pg_temp.verify((SELECT NOT permitted AND event_id IS NULL
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9205))),
  'a grant for one decision does not expose another decision');
SELECT pg_temp.verify((SELECT permitted AND event='decision.refused' AND outcome='changed'
      AND action_ref=pg_temp.id(9308) AND revision=pg_temp.id(9309)
      AND requested_action_ref=pg_temp.id(9308) AND requested_revision=pg_temp.id(9333)
      AND rule_snapshot=pg_temp.id(11003) AND rule_name='review previous revision'
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305)) WHERE event_id=pg_temp.id(9320)),
  'a refusal preserves the submitted revision, its rule check and the distinct effective revision');
DELETE FROM private_details WHERE organization='red' AND id=pg_temp.id(11002);
SELECT pg_temp.verify((SELECT permitted AND body IS NULL AND detail_id=pg_temp.id(11002)
      AND actor='lee' AND event='decision.closed' AND outcome='approved'
      AND action_ref=pg_temp.id(9308) AND revision=pg_temp.id(9309)
      AND rule_snapshot=pg_temp.id(11001) AND rule_name='review expenditure'
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305)) WHERE event_id=pg_temp.id(9325))
    AND (SELECT array_agg(event_position ORDER BY event_position)=ARRAY[1,2,3,4,5,6,7]::bigint[]
        FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305))),
  'removing the body preserves the historical rule and action, including the earlier refusals');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify((SELECT NOT permitted AND event_id IS NULL
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305))),
  'the same person cannot use another organization to read the history');
SET LOCAL dream_agent.organization='red';
DELETE FROM audit_readers WHERE person='pat';
SELECT pg_temp.verify((SELECT NOT permitted AND event_id IS NULL
    FROM pg_temp.read_decision_audit('red','pat',pg_temp.id(9305))),
  'a fresh read enforces revocation even when a previous read succeeded');
ROLLBACK;
RESET ROLE;
\echo Verified scoped decision audit, revoked access and rule evidence after content removal
