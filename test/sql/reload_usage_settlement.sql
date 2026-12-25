BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((pg_temp.settle(48021,1300,'credits-v2',3032,2)).id=pg_temp.id(48020),
  'duplicate delivery returns the first receipt');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48021,1301,'credits-v2',3032,2)$q$,'23514');
SELECT pg_temp.verify((SELECT count(*)=1 AND sum(cost_microdollars)=1300
    FROM agent_usage WHERE attempt_id=pg_temp.id(48010))
  AND (SELECT count(settled_at)=2 AND bool_and(outstanding_amount=0)
    FROM agent_exposure WHERE attempt_id=pg_temp.id(48010))
  AND (SELECT budget_id=pg_temp.id(48030) AND unit='microdollars' AND bound_amount=1250 AND actual_amount=1300
    FROM agent_charge_breaches('red',pg_temp.id(48010)))
  AND (SELECT status='finished' AND outcome->>'status'='cancelled' AND run_version=pg_temp.id(48005)
    FROM agent_runs WHERE id=pg_temp.id(48000)), 'late settlement retains the fault and the cancelled version');
SELECT agent_use_organization('blue');
SELECT pg_temp.reject($q$SELECT pg_temp.settle(48021,1300,'credits-v2',3032,2)$q$,'42501');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_charge_breaches('red',pg_temp.id(48010))),
  'another organization cannot see the breach');
COMMIT;
\echo Verified late settlement after cancellation, takeover, rollback, duplicate delivery and bound breach
