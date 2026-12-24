SET ROLE fixture_writer;
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=2
    AND count(*) FILTER (WHERE (recorded).ending='drained' AND (released).generation=2)=1
    AND count(*) FILTER (WHERE (recorded).ending='crashed' AND released IS NULL)=1
  FROM agent_recovery_processes('red',pg_temp.id(27010),pg_temp.id(27012))),
  'the original clean drain cannot mask a later crash in the same member');
SELECT pg_temp.verify((SELECT (snapshot).crash_count=1 FROM agent_recovery_sources('red',pg_temp.id(27010))),
  'one confirmed death survives takeover and reconnect');
SELECT pg_temp.reject($q$SELECT FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8912))$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=4 AND count((recorded).failure_sequence)=1
  FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8913))),
  'terminal completion keeps the original process outcomes under the current run version');
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and((recorded).ending='crashed')
  FROM agent_recovery_processes('red',pg_temp.id(8900),pg_temp.id(8902))),
  'recovery distinguishes two confirmed process deaths under the same successor');
COMMIT;
RESET ROLE;
\echo Verified process dispositions and original release identity across takeover and reconnect
