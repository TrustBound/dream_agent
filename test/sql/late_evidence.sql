-- Snapshot complete rows including lease and wake state, not just counts.
CREATE FUNCTION pg_temp.execution_state(target uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER AS $$
 SELECT jsonb_build_array(to_jsonb(r),to_jsonb(t),
   (SELECT jsonb_agg(to_jsonb(w) ORDER BY w.trigger_id,w.target_id)
    FROM agent_wakeups w WHERE w.organization=r.organization AND
    (w.root_run_id=r.root_run_id OR w.target_id=r.id)),
   (SELECT jsonb_agg(to_jsonb(s) ORDER BY s.sequence)
    FROM agent_steps s WHERE s.organization=r.organization AND s.run_id=r.id))
 FROM agent_runs r JOIN agent_run_trees t ON
    (r.organization,r.root_run_id)=(t.organization,t.root_run_id)
 WHERE r.id=target AND r.organization=current_setting('dream_agent.organization')
$$;
CREATE FUNCTION pg_temp.check_late(target uuid, prior jsonb, receipt uuid, expected_action uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $$
DECLARE
 item agent_tool_evidence;
 observed record;
BEGIN
 PERFORM pg_temp.verify(prior=pg_temp.execution_state(target),'unchanged execution, lease, journal and wakes');
 SELECT * INTO STRICT item FROM agent_tool_evidence WHERE receipt_id=receipt AND run_id=target;
 PERFORM pg_temp.verify(item.action_ref=expected_action,'original tool action');
 EXECUTE $replay$
:resume
$replay$ INTO STRICT observed USING item.feed_id,NULL::uuid,NULL::bigint,'diagnostic',ARRAY[receipt];
 PERFORM pg_temp.verify(observed.event_id=receipt AND observed.run_id=target
   AND observed.provenance_ref=expected_action AND observed.payload_ref=item.body_ref,
   'authorized replay links the exact observation, action and fact');
 EXECUTE $replay$
:resume
$replay$ INTO STRICT observed USING item.feed_id,NULL::uuid,NULL::bigint,'diagnostic',ARRAY[]::uuid[];
 PERFORM pg_temp.verify(observed.event_id IS NULL,'revoked access hides late evidence');
 EXECUTE $replay$
:resume
$replay$ INTO STRICT observed USING item.feed_id,NULL::uuid,NULL::bigint,'public',ARRAY[receipt];
 PERFORM pg_temp.verify(observed.event_id IS NULL,'public access alone never returns the private receipt');
END
$$;
