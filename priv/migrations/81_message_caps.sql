--- migration:up
-- The publisher has already protected its current authority and ownership.
-- Charge only newly accepted messages. A refused candidate is durable but
-- never becomes a duplicate-window anchor or a successful workflow result.
CREATE TABLE agent_message_refusals (
  organization text NOT NULL,
  message_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  policy jsonb NOT NULL,
  publications numeric NOT NULL,
  deliveries numeric NOT NULL,
  proposed_deliveries numeric NOT NULL,
  PRIMARY KEY(organization,message_id),
  FOREIGN KEY(organization,message_id) REFERENCES agent_topic_messages(organization,id),
  FOREIGN KEY(organization,root_run_id) REFERENCES agent_run_trees
);
ALTER TABLE agent_message_refusals ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_message_refusals FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_message_refusals
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_keep_message_refusal BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_message_refusals FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE INDEX agent_publications_by_source ON agent_topic_messages(organization,caused_by_run)
  WHERE status='accepted' AND caused_by_run IS NOT NULL;
CREATE TABLE agent_message_usage (
  organization text NOT NULL,
  root_run_id uuid NOT NULL,
  publications numeric NOT NULL,
  deliveries numeric NOT NULL,
  PRIMARY KEY(organization,root_run_id),
  FOREIGN KEY(organization,root_run_id) REFERENCES agent_run_trees
);
ALTER TABLE agent_message_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_message_usage FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_message_usage
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));

-- Include accepted historical fan-outs when a tree first publishes after
-- upgrade. A single tree row serializes admission across distinct keys.
CREATE FUNCTION agent_charge_messages(tenant text, source_run uuid, targets agent_delivery_target[])
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  recipients numeric := cardinality(targets);
  tree uuid;
  policies jsonb;
  policy jsonb;
  used agent_message_usage;
  unit text;
  allowance numeric;
BEGIN
  SELECT root_run_id INTO STRICT tree FROM agent_runs WHERE organization=tenant AND id=source_run;
  UPDATE agent_run_trees SET generation=generation WHERE organization=tenant AND root_run_id=tree;
  SELECT limits->'message_caps' INTO STRICT policies FROM agent_runs
    WHERE organization=tenant AND id=tree FOR SHARE;
  SELECT * INTO used FROM agent_message_usage WHERE organization=tenant AND root_run_id=tree FOR UPDATE;
  IF NOT FOUND THEN
    INSERT INTO agent_message_usage
      SELECT tenant,tree,count(DISTINCT m.id),count(d.id) FROM agent_runs r
      JOIN agent_topic_messages m ON m.organization=r.organization AND m.caused_by_run=r.id
      LEFT JOIN agent_deliveries d ON d.organization=m.organization AND d.message_id=m.id
      WHERE r.organization=tenant AND r.root_run_id=tree AND m.status='accepted'
      RETURNING * INTO STRICT used;
  END IF;
  FOR policy IN SELECT value FROM jsonb_array_elements(policies) LOOP
    unit := policy->>'unit';
    IF unit IN ('no_publications','no_deliveries') AND NOT (policy ? 'count') THEN
      allowance := 0;
    ELSIF unit IN ('publications','deliveries') AND jsonb_typeof(policy->'count')='number' THEN
      allowance := (policy->>'count')::numeric;
      IF allowance<=0 OR allowance<>trunc(allowance) THEN
        RAISE EXCEPTION 'Positive message count required' USING ERRCODE='23514';
      END IF;
    ELSE
      RAISE EXCEPTION 'Explicit message policy required' USING ERRCODE='23514';
    END IF;
    IF (unit IN ('no_publications','publications') AND used.publications+1>allowance)
       OR (unit IN ('no_deliveries','deliveries') AND recipients>0 AND used.deliveries+recipients>allowance) THEN
      RETURN policy;
    END IF;
  END LOOP;
  UPDATE agent_message_usage SET publications=publications+1,deliveries=deliveries+recipients
    WHERE organization=tenant AND root_run_id=tree;
  RETURN NULL;
END
$body$;
CREATE OR REPLACE FUNCTION agent_save_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_delivery_target[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $publish$
DECLARE
  refusal jsonb;
  accepted timestamptz;
  target agent_delivery_target;
BEGIN
  PERFORM FROM agent_publication_locks WHERE organization=tenant AND topic=channel
    AND message_key=identity_key AND holder=pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Publication lock required' USING ERRCODE='55000';
  END IF;
  IF prior IS NOT NULL THEN
    PERFORM FROM agent_topic_messages WHERE organization=tenant AND id=prior
      AND topic=channel AND message_key=identity_key AND status='accepted';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Publication scope changed' USING ERRCODE='55000';
    END IF;
    RETURN prior;
  END IF;
  IF targets IS NULL THEN
    RAISE EXCEPTION 'Missing delivery plan' USING ERRCODE='23502';
  END IF;
  IF source_run IS NOT NULL THEN
    refusal := agent_charge_messages(tenant,source_run,targets);
    IF refusal IS NOT NULL THEN
      INSERT INTO agent_topic_messages(organization,id,topic,codec_version,message_key,subject,
        data_ref,publisher_ref,caused_by_run,status,published_at)
        VALUES(tenant,proposed,channel,codec,identity_key,subject_key,payload,publisher,
          source_run,'refused',clock_timestamp());
      INSERT INTO agent_message_refusals
        SELECT tenant,proposed,u.root_run_id,refusal,u.publications,u.deliveries,cardinality(targets)
        FROM agent_message_usage u JOIN agent_runs r USING(organization,root_run_id)
        WHERE r.organization=tenant AND r.id=source_run;
      RETURN NULL;
    END IF;
  END IF;
  accepted := clock_timestamp();
  INSERT INTO agent_topic_messages
    (organization,id,topic,codec_version,message_key,subject,data_ref,publisher_ref,
      caused_by_run,status,published_at)
    VALUES (tenant,proposed,channel,codec,identity_key,subject_key,payload,publisher,
      source_run,'accepted',accepted);
  FOREACH target IN ARRAY targets LOOP
    INSERT INTO agent_deliveries
      (organization,id,message_id,agent_ref,subject,session_id,status,created_at)
      VALUES (tenant,target.delivery,proposed,target.subscriber,subject_key,
        target.bound_session,'pending',accepted);
    PERFORM agent_enqueue_wakeup(tenant,
      ROW(proposed,target.delivery,'topic_delivery')::agent_work_target,NULL,accepted);
  END LOOP;
  RETURN proposed;
END
$publish$;
CREATE OR REPLACE FUNCTION agent_save_ordered_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  plan agent_delivery_target[];
  target agent_ordered_delivery;
  saved uuid;
BEGIN
  IF targets IS NOT NULL AND prior IS NULL THEN
    plan := ARRAY(SELECT ROW(delivery,subscriber,bound_session)::agent_delivery_target
                  FROM unnest(targets));
  END IF;
  saved := agent_save_publication(tenant,channel,identity_key,prior,proposed,codec,
    subject_key,payload,publisher,source_run,plan);
  IF saved IS NULL OR prior IS NOT NULL THEN RETURN saved; END IF;
  -- Lock sessions in a common order across overlapping fan-outs. Keep
  -- the supplied target order within a session.
  FOR target IN SELECT delivery,subscriber,bound_session,source_ref
      FROM unnest(targets) WITH ORDINALITY ORDER BY bound_session,ordinality LOOP
    INSERT INTO agent_delivery_sources VALUES(tenant,target.delivery,target.source_ref);
    IF target.bound_session IS NOT NULL THEN
      PERFORM agent_order_delivery(tenant,target.bound_session,target.source_ref,target.delivery);
    END IF;
  END LOOP;
  RETURN saved;
END
$body$;
CREATE OR REPLACE FUNCTION agent_publish_in_window(
  tenant text, channel text, identity_key text, policy agent_window_mode, duration_ns numeric,
  proposed uuid, codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  current_key agent_publication_locks;
  previous agent_topic_messages;
  observed timestamptz;
  saved uuid;
BEGIN
  IF source_run IS NOT NULL THEN
    PERFORM FROM agent_run_trees t JOIN agent_runs r USING(organization,root_run_id)
      WHERE t.organization=tenant AND r.id=source_run FOR UPDATE OF t;
  END IF;
  PERFORM agent_lock_publication(tenant,channel,identity_key);
  SELECT * INTO STRICT current_key FROM agent_publication_locks
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  IF EXISTS (SELECT FROM agent_message_refusals f JOIN agent_topic_messages m
      ON m.organization=f.organization AND m.id=f.message_id
      WHERE f.organization=tenant AND f.message_id=proposed AND m.caused_by_run=source_run
        AND m.topic=channel AND m.message_key=identity_key AND m.codec_version=codec
        AND m.subject IS NOT DISTINCT FROM subject_key AND m.data_ref=payload AND m.publisher_ref=publisher) THEN
    RETURN NULL;
  END IF;
  -- Recover the latest accepted event on upgrade before the first new write.
  SELECT * INTO previous FROM agent_topic_messages
    WHERE organization=tenant AND topic=channel AND message_key=identity_key AND status='accepted'
      AND (current_key.accepted_message IS NULL OR id=current_key.accepted_message)
    ORDER BY published_at DESC,id DESC;
  observed := clock_timestamp();
  IF agent_window_open(policy,duration_ns,previous.published_at,current_key.latest_duplicate,observed) THEN
    IF policy='sliding' THEN
      UPDATE agent_publication_locks
        SET accepted_message=previous.id,latest_duplicate=greatest(latest_duplicate,observed)
        WHERE organization=tenant AND topic=channel AND message_key=identity_key;
    END IF;
    RETURN previous.id;
  END IF;
  saved := agent_save_ordered_publication(tenant,channel,identity_key,NULL,proposed,codec,
    subject_key,payload,publisher,source_run,targets);
  IF saved IS NULL THEN RETURN NULL; END IF;
  UPDATE agent_publication_locks SET accepted_message=saved,latest_duplicate=NULL
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  RETURN saved;
END
$body$;
CREATE OR REPLACE FUNCTION agent_finish_publication_stage(tenant text, member uuid, worker uuid,
  claim bigint, expected uuid, slot text, plan_ref uuid, checked_in xid8, authority uuid,
  identity_key text, subject_key text, payload uuid, policy agent_window_mode,
  duration_ns numeric, targets agent_ordered_delivery[])
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  stage agent_publication_stages;
  saved uuid;
BEGIN
  parent := agent_lock_worker(tenant,member,worker,claim);
  SELECT p.* INTO stage FROM agent_publication_stages p
    JOIN agent_steps s USING (organization,session_id,sequence,run_id)
    WHERE p.organization=tenant AND p.run_id=member AND s.workflow_key=slot
      AND s.definition_version=parent.definition_version AND s.payload_ref=plan_ref
      AND s.state='started' AND s.start_transaction<>pg_current_xact_id();
  IF NOT FOUND OR parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected
    OR checked_in IS DISTINCT FROM pg_current_xact_id() OR authority IS NULL OR targets IS NULL THEN
    RAISE EXCEPTION 'Current publication authority and admitted plan required' USING ERRCODE='55000';
  END IF;
  saved := agent_publish_in_window(tenant,stage.topic,identity_key,policy,duration_ns,
    stage.proposed,stage.codec_version,subject_key,payload,parent.agent_ref,member,targets);
  IF saved IS NULL THEN
    PERFORM agent_lock_worker(tenant,member,worker,claim);
    RETURN NULL;
  END IF;
  INSERT INTO agent_stage_messages VALUES(tenant,parent.session_id,stage.sequence,saved,authority);
  PERFORM agent_finish_step(tenant,member,worker,claim,stage.sequence,stage.input_ref,'{}','{}','{}','{}');
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=81;
--- migration:down
CREATE OR REPLACE FUNCTION agent_finish_publication_stage(tenant text, member uuid, worker uuid,
  claim bigint, expected uuid, slot text, plan_ref uuid, checked_in xid8, authority uuid,
  identity_key text, subject_key text, payload uuid, policy agent_window_mode,
  duration_ns numeric, targets agent_ordered_delivery[])
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  stage agent_publication_stages;
  saved uuid;
BEGIN
  parent := agent_lock_worker(tenant,member,worker,claim);
  SELECT p.* INTO stage FROM agent_publication_stages p
    JOIN agent_steps s USING (organization,session_id,sequence,run_id)
    WHERE p.organization=tenant AND p.run_id=member AND s.workflow_key=slot
      AND s.definition_version=parent.definition_version AND s.payload_ref=plan_ref
      AND s.state='started' AND s.start_transaction<>pg_current_xact_id();
  IF NOT FOUND OR parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected
    OR checked_in IS DISTINCT FROM pg_current_xact_id() OR authority IS NULL OR targets IS NULL THEN
    RAISE EXCEPTION 'Current publication authority and admitted plan required' USING ERRCODE='55000';
  END IF;
  saved := agent_publish_in_window(tenant,stage.topic,identity_key,policy,duration_ns,
    stage.proposed,stage.codec_version,subject_key,payload,parent.agent_ref,member,targets);
  INSERT INTO agent_stage_messages VALUES(tenant,parent.session_id,stage.sequence,saved,authority);
  PERFORM agent_finish_step(tenant,member,worker,claim,stage.sequence,stage.input_ref,'{}','{}','{}','{}');
  RETURN saved;
END
$body$;
CREATE OR REPLACE FUNCTION agent_publish_in_window(
  tenant text, channel text, identity_key text, policy agent_window_mode, duration_ns numeric,
  proposed uuid, codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  current_key agent_publication_locks;
  previous agent_topic_messages;
  observed timestamptz;
  saved uuid;
BEGIN
  PERFORM agent_lock_publication(tenant,channel,identity_key);
  SELECT * INTO STRICT current_key FROM agent_publication_locks
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  -- Recover the latest accepted event on upgrade before the first new write.
  SELECT * INTO previous FROM agent_topic_messages
    WHERE organization=tenant AND topic=channel AND message_key=identity_key AND status='accepted'
      AND (current_key.accepted_message IS NULL OR id=current_key.accepted_message)
    ORDER BY published_at DESC,id DESC;
  observed := clock_timestamp();
  IF agent_window_open(policy,duration_ns,previous.published_at,current_key.latest_duplicate,observed) THEN
    IF policy='sliding' THEN
      UPDATE agent_publication_locks
        SET accepted_message=previous.id,latest_duplicate=greatest(latest_duplicate,observed)
        WHERE organization=tenant AND topic=channel AND message_key=identity_key;
    END IF;
    RETURN previous.id;
  END IF;
  saved := agent_save_ordered_publication(tenant,channel,identity_key,NULL,proposed,codec,
    subject_key,payload,publisher,source_run,targets);
  UPDATE agent_publication_locks SET accepted_message=saved,latest_duplicate=NULL
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  RETURN saved;
END
$body$;
CREATE OR REPLACE FUNCTION agent_save_ordered_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  plan agent_delivery_target[];
  target agent_ordered_delivery;
  saved uuid;
BEGIN
  IF targets IS NOT NULL AND prior IS NULL THEN
    plan := ARRAY(SELECT ROW(delivery,subscriber,bound_session)::agent_delivery_target
                  FROM unnest(targets));
  END IF;
  saved := agent_save_publication(tenant,channel,identity_key,prior,proposed,codec,
    subject_key,payload,publisher,source_run,plan);
  IF prior IS NOT NULL THEN RETURN saved; END IF;
  -- Lock sessions in a common order across overlapping fan-outs. Keep
  -- the supplied target order within a session.
  FOR target IN SELECT delivery,subscriber,bound_session,source_ref
      FROM unnest(targets) WITH ORDINALITY ORDER BY bound_session,ordinality LOOP
    INSERT INTO agent_delivery_sources VALUES(tenant,target.delivery,target.source_ref);
    IF target.bound_session IS NOT NULL THEN
      PERFORM agent_order_delivery(tenant,target.bound_session,target.source_ref,target.delivery);
    END IF;
  END LOOP;
  RETURN saved;
END
$body$;
CREATE OR REPLACE FUNCTION agent_save_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_delivery_target[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $publish$
DECLARE
  accepted timestamptz;
  target agent_delivery_target;
BEGIN
  PERFORM FROM agent_publication_locks WHERE organization=tenant AND topic=channel
    AND message_key=identity_key AND holder=pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Publication lock required' USING ERRCODE='55000';
  END IF;
  IF prior IS NOT NULL THEN
    PERFORM FROM agent_topic_messages WHERE organization=tenant AND id=prior
      AND topic=channel AND message_key=identity_key AND status='accepted';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Publication scope changed' USING ERRCODE='55000';
    END IF;
    RETURN prior;
  END IF;
  IF targets IS NULL THEN
    RAISE EXCEPTION 'Missing delivery plan' USING ERRCODE='23502';
  END IF;
  accepted := clock_timestamp();
  INSERT INTO agent_topic_messages
    (organization,id,topic,codec_version,message_key,subject,data_ref,publisher_ref,
      caused_by_run,status,published_at)
    VALUES (tenant,proposed,channel,codec,identity_key,subject_key,payload,publisher,
      source_run,'accepted',accepted);
  FOREACH target IN ARRAY targets LOOP
    INSERT INTO agent_deliveries
      (organization,id,message_id,agent_ref,subject,session_id,status,created_at)
      VALUES (tenant,target.delivery,proposed,target.subscriber,subject_key,
        target.bound_session,'pending',accepted);
    PERFORM agent_enqueue_wakeup(tenant,
      ROW(proposed,target.delivery,'topic_delivery')::agent_work_target,NULL,accepted);
  END LOOP;
  RETURN proposed;
END
$publish$;
DROP FUNCTION agent_charge_messages(text,uuid,agent_delivery_target[]);
DROP TABLE agent_message_usage;
DROP INDEX agent_publications_by_source;
DROP TABLE agent_message_refusals;
UPDATE agent_schema_version SET version=80;
--- migration:end
