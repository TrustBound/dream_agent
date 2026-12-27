-- One authored goal and one request. The order lookup is an authorized
-- fixture input. Neither approval nor a payment implies email delivery.
INSERT INTO agent_content_bodies VALUES
 ('red',pg_temp.id(99620),'Refund order 1182 and email me confirmation.'),
 ('red',pg_temp.id(99621),'refund'),('red',pg_temp.id(99622),'confirmation');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(99653),'support_manager'),
 ('red',pg_temp.id(99654),'Nobody approved the refund in time.');
INSERT INTO agent_goals VALUES
 ('red',pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99625),pg_temp.id(99626),pg_temp.id(99620));
INSERT INTO agent_requirements VALUES
 ('red',pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99627),pg_temp.id(99621)),
 ('red',pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99628),pg_temp.id(99622));
UPDATE agent_runs SET goal_ref=pg_temp.id(99623) WHERE id=pg_temp.id(99600);
INSERT INTO agent_goal_runs VALUES ('red',pg_temp.id(99623),pg_temp.id(99624),pg_temp.id(99600));
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(99601),pg_temp.id(99629),
 pg_temp.id(99620))).accepted_position=1,'original order input');
SELECT agent_record_processing('red',pg_temp.id(99601),1,'started');
INSERT INTO agent_feeds VALUES ('red',pg_temp.id(99630),pg_temp.id(99600));
