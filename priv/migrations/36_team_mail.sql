--- migration:up
-- Preserve only references in the envelope. The body, including any
-- derived notice, stays in separately authorized and removable storage.
CREATE TABLE agent_team_mail (
  organization text NOT NULL,
  team_id uuid NOT NULL,
  action_ref uuid NOT NULL,
  revision uuid NOT NULL,
  sender uuid NOT NULL,
  recipient uuid NOT NULL,
  authority_ref uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('message','idle')),
  body_ref uuid NOT NULL,
  source_session uuid,
  source_sequence bigint,
  accepted_at timestamptz NOT NULL,
  PRIMARY KEY (organization,action_ref),
  UNIQUE (organization,action_ref,recipient),
  CHECK ((kind='idle')=(source_session IS NOT NULL)),
  CHECK ((kind='idle')=(source_sequence IS NOT NULL)),
  FOREIGN KEY (organization,team_id,sender)
    REFERENCES agent_team_members(organization,team_id,run_id),
  FOREIGN KEY (organization,team_id,recipient)
    REFERENCES agent_team_members(organization,team_id,run_id),
  FOREIGN KEY (organization,source_session,source_sequence,sender)
    REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY (organization,action_ref,recipient)
    REFERENCES agent_wakeups(organization,trigger_id,target_id)
);
CREATE INDEX agent_team_inbox ON agent_team_mail(organization,team_id,recipient);

CREATE TABLE agent_team_deliveries (
  organization text NOT NULL,
  action_ref uuid NOT NULL,
  recipient uuid NOT NULL,
  authority_ref uuid NOT NULL,
  recipient_session uuid NOT NULL,
  recipient_sequence bigint NOT NULL,
  PRIMARY KEY (organization,action_ref),
  UNIQUE (organization,recipient_session,recipient_sequence),
  FOREIGN KEY (organization,action_ref,recipient)
    REFERENCES agent_team_mail(organization,action_ref,recipient),
  FOREIGN KEY (organization,recipient_session,recipient_sequence,recipient)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
ALTER TABLE agent_team_mail ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_team_mail FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_team_mail
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
ALTER TABLE agent_team_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_team_deliveries FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_team_deliveries
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_preserve_team_mail BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_team_mail FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_team_delivery BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_team_deliveries FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE TYPE agent_team_letter AS (
  action_ref uuid, revision uuid, recipient uuid, kind text,
  body_ref uuid, source_session uuid, source_sequence bigint
);
-- Only a trusted adapter may construct this transaction's decision after
-- locking the current policy, actor, exact contents and source permissions.
CREATE TYPE agent_team_mail_grant AS (
  checked_in xid8, actor agent_team_actor, authority_ref uuid, purpose text,
  permitted boolean, sender uuid, letter agent_team_letter
);
CREATE FUNCTION agent_require_team_mail(
  actor agent_team_actor, purpose text, sender uuid, letter agent_team_letter, basis agent_team_mail_grant
) RETURNS void LANGUAGE plpgsql AS $body$
BEGIN
  IF basis.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR basis.actor IS DISTINCT FROM actor OR basis.authority_ref IS NULL
     OR basis.permitted IS NOT TRUE OR basis.purpose IS DISTINCT FROM purpose
     OR basis.sender IS DISTINCT FROM sender OR basis.letter IS DISTINCT FROM letter THEN
    RAISE EXCEPTION 'Current authority required for this delivery' USING ERRCODE='insufficient_privilege';
  END IF;
END
$body$;

CREATE FUNCTION agent_save_team_mail(
  actor agent_team_actor, letter agent_team_letter, basis agent_team_mail_grant
) RETURNS agent_team_mail LANGUAGE plpgsql AS $body$
DECLARE
  existing agent_team_mail;
  tree uuid;
  lead uuid;
  accepted timestamptz;
BEGIN
  PERFORM agent_require_team_mail(actor,'send',actor.member,letter,basis);
  PERFORM agent_lock_team_member(actor);
  SELECT t.root_run_id,t.lead_id INTO STRICT tree,lead FROM agent_teams t
    WHERE (t.organization,t.id)=(actor.organization,actor.team_id);
  SELECT m.* INTO existing FROM agent_team_mail m
    WHERE (m.organization,m.action_ref)=(actor.organization,letter.action_ref);
  IF FOUND THEN
    IF (existing.team_id,existing.sender,existing.revision,existing.recipient,existing.kind,
        existing.body_ref,existing.source_session,existing.source_sequence) IS DISTINCT FROM
       (actor.team_id,actor.member,letter.revision,letter.recipient,letter.kind,
        letter.body_ref,letter.source_session,letter.source_sequence) THEN
      RAISE EXCEPTION 'Team message changed' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
    RETURN existing;
  END IF;
  IF NOT EXISTS(SELECT FROM agent_team_members m JOIN agent_runs r
      ON (r.organization,r.id,r.root_run_id)=(m.organization,m.run_id,m.root_run_id)
      WHERE (m.organization,m.team_id,m.run_id)=(actor.organization,actor.team_id,letter.recipient)
        AND r.status<>'finished') THEN
    RAISE EXCEPTION 'Team recipient unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF letter.kind='idle' AND (letter.recipient IS DISTINCT FROM lead OR NOT EXISTS(
      SELECT FROM agent_steps s
      WHERE (s.organization,s.run_id,s.session_id,s.sequence,s.result_ref)=
        (actor.organization,actor.member,letter.source_session,letter.source_sequence,letter.body_ref)
        AND s.state='finished')) THEN
    RAISE EXCEPTION 'Report does not match the sender and lead' USING ERRCODE='check_violation';
  END IF;
  accepted := clock_timestamp();
  PERFORM agent_enqueue_wakeup(actor.organization,
    ROW(letter.action_ref,letter.recipient,'team.'||letter.kind)::agent_work_target,tree,accepted);
  INSERT INTO agent_team_mail(organization,team_id,action_ref,revision,sender,recipient,
      authority_ref,kind,body_ref,source_session,source_sequence,accepted_at)
    VALUES(actor.organization,actor.team_id,letter.action_ref,letter.revision,actor.member,letter.recipient,
      basis.authority_ref,letter.kind,letter.body_ref,letter.source_session,letter.source_sequence,accepted)
    RETURNING * INTO existing;
  RETURN existing;
END
$body$;

-- The reader submits fresh decisions for the specific sources it can read.
-- A denied item remains pending. A mailbox read does not acknowledge it.
CREATE FUNCTION agent_load_team_mail(actor agent_team_actor, grants agent_team_mail_grant[])
RETURNS SETOF agent_team_mail LANGUAGE plpgsql AS $body$
BEGIN
  PERFORM agent_lock_team_member(actor);
  RETURN QUERY
    SELECT m.* FROM agent_team_mail m JOIN agent_wakeups w
      ON (w.organization,w.trigger_id,w.target_id)=(m.organization,m.action_ref,m.recipient)
    WHERE (m.organization,m.team_id,m.recipient)=(actor.organization,actor.team_id,actor.member)
      AND w.disposition IN ('ready','claimed')
      AND EXISTS(SELECT FROM unnest(grants) g
        WHERE g.checked_in=pg_current_xact_id() AND g.permitted AND g.authority_ref IS NOT NULL
          AND g.purpose='read' AND g.actor=agent_load_team_mail.actor AND g.sender=m.sender
          AND g.letter=ROW(m.action_ref,m.revision,m.recipient,m.kind,m.body_ref,
            m.source_session,m.source_sequence)::agent_team_letter)
    ORDER BY m.accepted_at,m.action_ref;
END
$body$;

CREATE FUNCTION agent_take_team_mail(
  actor agent_team_actor, action uuid, basis agent_team_mail_grant
) RETURNS agent_team_deliveries LANGUAGE plpgsql AS $body$
DECLARE
  message agent_team_mail;
  delivered agent_steps;
  receipt agent_team_deliveries;
BEGIN
  PERFORM agent_lock_team_member(actor);
  SELECT m.* INTO message FROM agent_team_mail m JOIN agent_wakeups w
    ON (w.organization,w.trigger_id,w.target_id)=(m.organization,m.action_ref,m.recipient)
    WHERE (m.organization,m.team_id,m.recipient,m.action_ref)=
          (actor.organization,actor.team_id,actor.member,action)
      AND w.disposition IN ('ready','claimed') FOR UPDATE OF w;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  PERFORM agent_require_team_mail(actor,'take',message.sender,ROW(message.action_ref,message.revision,
    message.recipient,message.kind,message.body_ref,message.source_session,message.source_sequence)::agent_team_letter,basis);
  delivered := agent_start_step(actor.organization,actor.member,actor.worker,actor.generation,
    'notice',NULL,NULL,message.body_ref,'{}');
  INSERT INTO agent_team_deliveries(organization,action_ref,recipient,authority_ref,recipient_session,recipient_sequence)
    VALUES(actor.organization,action,actor.member,basis.authority_ref,delivered.session_id,delivered.sequence)
    RETURNING * INTO receipt;
  UPDATE agent_wakeups SET disposition='consumed',claimed_generation=actor.generation
    WHERE (organization,trigger_id,target_id)=(actor.organization,action,actor.member);
  RETURN receipt;
END
$body$;

UPDATE agent_schema_version SET version=36;

--- migration:down
DROP FUNCTION agent_take_team_mail(agent_team_actor,uuid,agent_team_mail_grant);
DROP FUNCTION agent_load_team_mail(agent_team_actor,agent_team_mail_grant[]);
DROP FUNCTION agent_save_team_mail(agent_team_actor,agent_team_letter,agent_team_mail_grant);
DROP FUNCTION agent_require_team_mail(agent_team_actor,text,uuid,agent_team_letter,agent_team_mail_grant);
DROP TYPE agent_team_mail_grant,agent_team_letter;
DROP TABLE agent_team_deliveries,agent_team_mail;
UPDATE agent_schema_version SET version=35;

--- migration:end
