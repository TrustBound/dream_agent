SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[15],
                      'exposure terms schema version');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT spend_mode IS NULL AND cap_amount IS NULL
  AND cap_unit IS NULL AND budget_scope IS NULL AND price_version='catalog'
  AND bound_amount=1250 AND settled_at IS NOT NULL
  FROM agent_exposure WHERE attempt_id=pg_temp.id(300)),
  'do not infer a past mode from a live budget on migration');
SELECT pg_temp.reject($q$INSERT INTO agent_budgets (organization,id,scope,amount,unit)
  VALUES ('red',pg_temp.id(7300),'tree',500,'credits')$q$, '23502');

-- Mirror the existing monetary ledger fixtures. No shipped monetary amount.
INSERT INTO agent_budgets (organization,id,scope,amount,unit,spend_mode) VALUES
  ('red',pg_temp.id(7300),'tree',5000000,'microdollars','reservation'),
  ('red',pg_temp.id(7301),'organization',500,'credits','reported_spend');
INSERT INTO agent_billable_attempts
  (organization,attempt_id,run_id,session_id,sequence,provider,model,started_at)
VALUES
  ('red',pg_temp.id(7310),pg_temp.id(10),pg_temp.id(1),1,'example','small',now()),
  ('red',pg_temp.id(7311),pg_temp.id(10),pg_temp.id(1),1,'example','small',now());
INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,bound_amount,outstanding_amount,price_version,conversion_version)
VALUES
  ('red',pg_temp.id(7300),pg_temp.id(7310),1250,1250,'catalog',NULL),
  ('red',pg_temp.id(7301),pg_temp.id(7310),NULL,NULL,'catalog','credits-v1');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version)
  VALUES ('red',pg_temp.id(7300),pg_temp.id(7310),'catalog')$q$, '23505');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id)
  VALUES ('red',pg_temp.id(7300),pg_temp.id(7311))$q$, '23502');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version,spend_mode)
  VALUES ('red',pg_temp.id(7300),pg_temp.id(7311),'catalog','reported_spend')$q$, '23514');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version,cap_unit)
  VALUES ('red',pg_temp.id(7300),pg_temp.id(7311),'catalog','credits')$q$, '23514');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version)
  VALUES ('red',pg_temp.id(7399),pg_temp.id(7311),'catalog')$q$, '23503');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
UPDATE agent_budgets SET spend_mode='reported_spend', amount=500, unit='credits',
  scope='helper' WHERE id=pg_temp.id(7300);
INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version,conversion_version)
  VALUES ('red',pg_temp.id(7300),pg_temp.id(7311),'next','credits-v2');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT spend_mode='reservation' AND budget_scope='tree'
  AND cap_amount=5000000 AND cap_unit='microdollars' AND bound_amount=1250
  AND outstanding_amount=1250 AND price_version='catalog' AND conversion_version IS NULL
  FROM agent_exposure WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300)),
  'prior reservation survives a new mode');
SELECT pg_temp.verify((SELECT spend_mode='reported_spend' AND budget_scope='organization'
  AND cap_amount=500 AND cap_unit='credits' AND conversion_version='credits-v1'
  AND price_version='catalog' AND outstanding_amount IS NULL AND settled_at IS NULL
  FROM agent_exposure WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7301)),
  'one attempt keeps separate liability in an independent scope');
SELECT pg_temp.verify((SELECT spend_mode='reported_spend' AND budget_scope='helper'
  AND cap_amount=500 AND cap_unit='credits' AND price_version='next'
  AND outstanding_amount IS NULL AND conversion_version='credits-v2'
  FROM agent_exposure WHERE attempt_id=pg_temp.id(7311)),
  'later attempt records the new terms while cost remains unknown');
SELECT pg_temp.reject($q$UPDATE agent_exposure SET price_version='next'
  WHERE attempt_id=pg_temp.id(7310)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_exposure SET conversion_version=NULL
  WHERE budget_id=pg_temp.id(7301)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_exposure SET spend_mode='reported_spend'
  WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_exposure SET bound_amount=NULL
  WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_exposure SET cap_amount=500
  WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300)$q$, '23514');
UPDATE agent_exposure SET outstanding_amount=0,settled_at=now()
  WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT settled_at IS NOT NULL AND outstanding_amount=0
  AND spend_mode='reservation' AND bound_amount=1250 AND price_version='catalog'
  FROM agent_exposure WHERE attempt_id=pg_temp.id(7310) AND budget_id=pg_temp.id(7300)),
  'reconciliation retains the basis');
INSERT INTO agent_exposure (organization,budget_id,attempt_id,price_version,conversion_version)
VALUES ('red',pg_temp.id(7301),pg_temp.id(7311),'next','credits-v2');
ROLLBACK;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_exposure
  WHERE attempt_id=pg_temp.id(7311) AND budget_id=pg_temp.id(7301)),
  'aborted exposure and terms roll back together');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_exposure WHERE attempt_id=pg_temp.id(7310)),
  'no terms exposed through another tenant');
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version)
  VALUES ('blue',pg_temp.id(7300),pg_temp.id(7311),'catalog')$q$, '23503');
COMMIT;
RESET ROLE;
\echo 'Verified historical modes, independent scopes, known and unknown exposure, changed terms and rollback'
