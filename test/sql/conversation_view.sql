-- A harness owns its record of what a person sent or was shown. The
-- authorized ReadConversation callback applies that boundary in the store.
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization = 'red';
CREATE TEMP TABLE conversation_items (
  organization text, session_id uuid, position integer, sent_by text,
  shown_to text[], source_roles text[], body text
);
INSERT INTO conversation_items VALUES
  ('red',pg_temp.id(1),1,'lee','{}',ARRAY['member'],'question'),
  ('red',pg_temp.id(1),2,NULL,'{}',ARRAY['member'],'unreviewed draft'),
  ('red',pg_temp.id(1),3,NULL,'{}',ARRAY['member'],'tool arguments'),
  ('red',pg_temp.id(1),4,NULL,ARRAY['sam'],ARRAY['member'],'another audience'),
  ('red',pg_temp.id(1),5,NULL,ARRAY['lee'],ARRAY['removed'],'revoked source'),
  ('red',pg_temp.id(1),6,NULL,ARRAY['lee'],ARRAY['member'],'checked reply'),
  ('red',pg_temp.id(1),7,NULL,ARRAY['lee'],ARRAY['member'],NULL),
  ('red',pg_temp.id(2),1,'lee','{}',ARRAY['member'],'another session'),
  ('blue',pg_temp.id(1),1,'lee','{}',ARRAY['member'],'foreign content');

-- Bind the authorized reader once. A prior delivery cannot stand in for
-- current source permissions. Do not return the full journal to filter it.
WITH reader AS (
  SELECT 'red'::text AS tenant, 'lee'::text AS person, ARRAY['member'] AS roles
)
SELECT pg_temp.verify(array_agg(i.body ORDER BY i.position)=ARRAY['question','checked reply'],
  'only sent and shown content with current access survives')
FROM reader r
JOIN agent_sessions s ON (s.organization,s.id,s.created_by)=(r.tenant,pg_temp.id(1),r.person)
JOIN conversation_items i ON (i.organization,i.session_id)=(s.organization,s.id)
WHERE (i.sent_by=r.person OR r.person=ANY(i.shown_to)) AND i.body IS NOT NULL
  AND agent_visible_to_readers(
    ARRAY[ROW(r.tenant,r.person,r.roles,false)::agent_reader_columns],
    i.organization,NULL,false,i.source_roles,false);
ROLLBACK;
\echo Verified the owner conversation view excludes private, foreign, removed and revoked items
