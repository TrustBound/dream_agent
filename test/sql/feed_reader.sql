CREATE FUNCTION pg_temp.visible_events(after_cursor bigint, audience text, permitted uuid[])
 RETURNS uuid[] LANGUAGE plpgsql AS $reader$
DECLARE result uuid[];
BEGIN
 EXECUTE $query$
 WITH entries AS (
:resume
 )
 SELECT coalesce(array_agg(event_id ORDER BY position) FILTER (WHERE event_id IS NOT NULL),'{}')
 FROM entries WHERE cursor_matches
 $query$ INTO result USING pg_temp.id(87020),
   CASE WHEN after_cursor IS NOT NULL THEN pg_temp.id(87020) END, after_cursor, audience, permitted;
 RETURN result;
END
$reader$;
