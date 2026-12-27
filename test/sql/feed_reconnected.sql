DO $assertions$
DECLARE
 all_ids uuid[] := ARRAY(SELECT pg_temp.id(n) FROM generate_series(87061,87066) n);
 live uuid[] := ARRAY[pg_temp.id(87062)];
 tail uuid[] := pg_temp.visible_events(1,'public',all_ids);
BEGIN
 PERFORM pg_temp.verify(tail=ARRAY[pg_temp.id(87065),pg_temp.id(87066)]
  AND live||tail=pg_temp.visible_events(NULL,'public',all_ids)
  AND pg_temp.visible_events(4,'public',all_ids)=ARRAY[pg_temp.id(87066)]
  AND pg_temp.visible_events(6,'public',all_ids)='{}',
  'exact checked sequence across both child commits without diagnostics or repeats');
 PERFORM pg_temp.verify(pg_temp.visible_events(1,'diagnostic','{}')='{}'
  AND pg_temp.visible_events(1,'diagnostic',all_ids)=ARRAY[pg_temp.id(87061),pg_temp.id(87063),pg_temp.id(87064)]
  AND pg_temp.visible_events(1,'public',array_remove(all_ids,pg_temp.id(87065)))=ARRAY[pg_temp.id(87066)],
  'current authority filters diagnostics and checked entries independently');
END
$assertions$;
COMMIT;
