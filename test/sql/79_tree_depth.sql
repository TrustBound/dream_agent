BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject(format(
  'UPDATE agent_runs SET limits=jsonb_set(limits,''{depth}'',%L::jsonb)
     WHERE organization=''red'' AND id=pg_temp.id(8100)', bad
), '23514')
FROM unnest(ARRAY['-1','0.5','"1"','null']) bad;
UPDATE agent_runs SET limits=jsonb_set(limits,'{depth}','0')
  WHERE organization='red' AND id=pg_temp.id(8100);
SELECT agent_check_tree_capacity('red',pg_temp.id(8100),0,pg_temp.id(8100));
SELECT pg_temp.reject($q$SELECT agent_check_tree_capacity('red',pg_temp.id(8100),1,pg_temp.id(8100))$q$,'23514');
UPDATE agent_runs SET limits=jsonb_set(limits,'{depth}','1')
  WHERE organization='red' AND id=pg_temp.id(8100);
SELECT agent_check_tree_capacity('red',pg_temp.id(8100),1,pg_temp.id(8100));
ROLLBACK;
