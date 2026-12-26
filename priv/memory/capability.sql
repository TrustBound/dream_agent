-- Check on the same connection and search path used to install the index.
SELECT EXISTS (
  SELECT FROM pg_catalog.pg_extension e
  JOIN pg_catalog.pg_type t ON t.typnamespace=e.extnamespace AND t.typname='vector'
  WHERE e.extname='vector' AND pg_catalog.pg_type_is_visible(t.oid)
) AS vector_available;
