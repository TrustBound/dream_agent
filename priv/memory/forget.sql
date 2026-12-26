-- Bind collection, authorized readers for removal, current source permissions,
-- embedding space and exact requested references in the caller's transaction.
-- Remove memberships only. Body erasure is a separate authorized operation.
WITH RECURSIVE candidates AS MATERIALIZED (
 SELECT m.organization,m.collection,m.space,m.reference FROM agent_memory_entries m
 WHERE m.organization=current_setting('dream_agent.organization')
   AND m.collection=$1::uuid AND m.space=$4::uuid
   AND m.reference=ANY($5::uuid[])
), dependencies(organization,reference,source_ref) AS (
 SELECT organization,reference,reference FROM candidates
 UNION
 SELECT d.organization,d.reference,s.source_ref FROM dependencies d
 JOIN agent_content_sources s ON s.organization=d.organization AND s.derived_ref=d.source_ref
), permitted AS MATERIALIZED (
 SELECT c.* FROM candidates c
 JOIN agent_content_bodies b USING(organization,reference)
 WHERE NOT EXISTS (
   SELECT FROM dependencies d
   WHERE d.organization=c.organization AND d.reference=c.reference AND (
     (d.source_ref=ANY($3::uuid[])) IS NOT TRUE OR NOT EXISTS (
       SELECT FROM agent_content_bodies src
       WHERE src.organization=d.organization AND src.reference=d.source_ref
     )
   )
 )
), removed AS (
 DELETE FROM agent_memory_entries m USING permitted p
 WHERE m.organization=p.organization AND m.collection=p.collection
   AND m.space=p.space AND m.reference=p.reference
   AND agent_visible_to_readers($2::agent_reader_columns[],m.organization,
     m.owner_id,m.everyone,m.permitted_roles,m.only_owner)
 RETURNING m.reference
)
SELECT count(*) FROM removed;
