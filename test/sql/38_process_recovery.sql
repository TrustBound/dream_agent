SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[38],
  'process recovery schema version');
RESET ROLE;
SET ROLE fixture_writer;
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=4 AND
    array_agg((recorded).ending ORDER BY (registered).process_id)=ARRAY['parked','transferred','drained','crashed']
    AND count((recorded).failure_sequence)=1
  FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8912))),
  'recovery distinguishes three clean process endings from the confirmed death');
SELECT pg_temp.verify((SELECT (registered).generation=2 AND (recorded).generation=3
    AND (recorded).failure_sequence=1 AND released IS NULL
  FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8912))
  WHERE (registered).process_id=pg_temp.id(8924)),
  'an observation by a new generation preserves the process that died');
SELECT pg_temp.verify((SELECT (registered).process_id=pg_temp.id(8920) AND recorded IS NULL AND released IS NULL
  FROM agent_recovery_processes('red',pg_temp.id(8900),pg_temp.id(8902))),
  'a missing exit remains unresolved across a change of ownership');
SELECT pg_temp.verify((SELECT (snapshot).crash_count=0
  FROM agent_recovery_sources('red',pg_temp.id(8900))),
  'the missing exit cannot charge a crash to the parent');
SELECT pg_temp.verify((SELECT (recorded).ending='drained' AND (released).generation=2
    AND (released).owner_id=(registered).owner_id AND (released).root_run_id=pg_temp.id(27000)
  FROM agent_recovery_processes('red',pg_temp.id(27010),pg_temp.id(27012))),
  'the child is linked to its tree release even though its lead was parked');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_recovery_processes('red',pg_temp.id(27020),pg_temp.id(27022))),
  'a release without a registered member cannot fabricate an exit');
SELECT pg_temp.reject($q$SELECT FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8913))$q$,'55000');
SELECT agent_use_organization('blue');
SELECT pg_temp.reject($q$SELECT FROM agent_recovery_processes('red',pg_temp.id(8910),pg_temp.id(8912))$q$,'55000');
COMMIT;
RESET ROLE;
