GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON
  agent_procedure_versions,agent_procedure_publications TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES
 ('red',pg_temp.id(97001),'private instruction'),
 ('red',pg_temp.id(97002),'private edit'),
 ('red',pg_temp.id(97003),'source material');
INSERT INTO agent_content_sources VALUES ('red',pg_temp.id(97001),pg_temp.id(97003));
INSERT INTO agent_procedure_versions VALUES
 ('red',pg_temp.id(97000),'first',pg_temp.id(97001)),
 ('red',pg_temp.id(97000),'second',pg_temp.id(97002));
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_procedure_publications),
 'saving a version does not publish instructions');
INSERT INTO agent_procedure_publications
 (organization,decision_ref,procedure_ref,version,publisher,agent_refs,policy_ref,policy_version,verdict,decided_at)
SELECT 'red',pg_temp.id(n),pg_temp.id(97000),v,'lee',ARRAY[pg_temp.id(97010)],'trusted','rev-a',result,clock_timestamp()
 FROM (VALUES (97004,'first','allow'),(97005,'second','ask'),(97006,'second','deny')) AS review(n,v,result);
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_procedure_publications
 WHERE version='second' AND verdict='allow'),'editing does not transfer trust');
SELECT pg_temp.reject($q$UPDATE agent_procedure_versions SET content_ref=pg_temp.id(97002)$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_procedure_publications SET verdict='allow'$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_procedure_publications$q$,'23514');
SELECT pg_temp.reject($q$INSERT INTO agent_procedure_publications
 (organization,decision_ref,procedure_ref,version,publisher,agent_refs,verdict,decided_at)
 VALUES('red',pg_temp.id(97007),pg_temp.id(97000),'unknown','lee','{}','allow',now())$q$,'23503');
DELETE FROM agent_content_bodies WHERE reference IN (pg_temp.id(97001),pg_temp.id(97003));
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(p.publisher='lee' AND p.verdict='allow'
  AND p.policy_version='rev-a' AND p.agent_refs=ARRAY[pg_temp.id(97010)]
  AND s.source_ref=pg_temp.id(97003) AND b.body IS NULL
  AND position('private instruction' IN row_to_json(p)::text)=0)
 FROM agent_procedure_publications p JOIN agent_procedure_versions v USING(organization,procedure_ref,version)
 JOIN agent_content_removals r ON (r.organization,r.reference)=(v.organization,v.content_ref)
 JOIN agent_content_sources s ON (s.organization,s.derived_ref)=(v.organization,v.content_ref)
 LEFT JOIN agent_content_bodies b ON (b.organization,b.reference)=(v.organization,v.content_ref)
 WHERE p.decision_ref=pg_temp.id(97004)),'immutable attribution and source identity survive removal');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_procedure_publications)
 AND NOT EXISTS(SELECT FROM agent_procedure_versions),'no publication data crosses organizations');
SELECT pg_temp.reject($q$INSERT INTO agent_procedure_versions
 VALUES('blue',pg_temp.id(97000),'first',pg_temp.id(97001))$q$,'23503');
ROLLBACK;
