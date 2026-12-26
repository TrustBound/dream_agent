-- Resolve the feed under current authority before invoking this query.
-- $1 is the authorized feed. $2 and $3 are the resume feed and position,
-- both NULL for the beginning. $4 is the authorized visibility. $5 holds
-- event references authorized for the current audience and sources.
-- The adapter rejects a false cursor_matches before dispatch. A true row
-- with a NULL event means there is no matching entry. Never load a body here.
WITH scope AS (
 SELECT current_setting('dream_agent.organization') AS organization,
        $1::uuid AS feed_id, $3::bigint AS after_position,
        CASE WHEN $2::uuid IS NULL THEN $3 IS NULL
             ELSE $2 IS NOT DISTINCT FROM $1 AND $3 IS NOT NULL END AS cursor_matches
)
SELECT s.cursor_matches,e.feed_id,e.position,e.event_id,e.run_id,e.visibility,
       e.payload_ref,e.provenance_ref
FROM scope s
LEFT JOIN agent_feed_entries e
  ON s.cursor_matches AND e.organization=s.organization AND e.feed_id=s.feed_id
 AND (s.after_position IS NULL OR e.position>s.after_position)
 AND e.visibility=$4::text AND e.event_id=ANY($5::uuid[])
ORDER BY e.position;
