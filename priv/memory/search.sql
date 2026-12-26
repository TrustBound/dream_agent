-- The trusted adapter binds a collection, current readers, permitted content
-- references for this audience and an embedding space. Recheck every upstream
-- source, including sources of sources, before evaluating a distance.
WITH RECURSIVE candidates AS MATERIALIZED (
 SELECT m.* FROM agent_memory_entries m
 WHERE m.organization=current_setting('dream_agent.organization')
   AND m.collection=$1::uuid AND m.space=$4::uuid
   AND agent_visible_to_readers($2::agent_reader_columns[],m.organization,
     m.owner_id,m.everyone,m.permitted_roles,m.only_owner)
), dependencies(organization,reference,source_ref) AS (
 SELECT organization,reference,reference FROM candidates
 UNION
 SELECT d.organization,d.reference,s.source_ref FROM dependencies d
 JOIN agent_content_sources s ON s.organization=d.organization AND s.derived_ref=d.source_ref
), permitted AS MATERIALIZED (
 SELECT c.*,b.body FROM candidates c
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
), matches AS (
 SELECT reference,body,origin,owner_id,everyone,permitted_roles,only_owner,
   CASE WHEN $5='text' THEN ts_rank(to_tsvector($6::regconfig,document),plainto_tsquery($6::regconfig,$7))
        WHEN $5='cosine' THEN -(embedding <=> $8::vector)
        WHEN $5='l2' THEN -(embedding <-> $8::vector)
        WHEN $5='inner_product' THEN -(embedding <#> $8::vector) END AS score
 FROM permitted
 WHERE CASE WHEN $5='text' THEN to_tsvector($6::regconfig,document) @@ plainto_tsquery($6::regconfig,$7)
            ELSE true END
)
SELECT * FROM matches ORDER BY score DESC,reference;
