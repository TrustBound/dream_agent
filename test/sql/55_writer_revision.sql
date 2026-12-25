SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_writer_revisions'),'writer revisions scoped on owner');
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_writer_revisions TO fixture_writer;
RESET ROLE;
