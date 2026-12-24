CREATE FUNCTION pg_temp.team_actor(n integer) RETURNS agent_team_actor LANGUAGE sql AS $$
 SELECT ROW('red',pg_temp.id(25100),pg_temp.id(n),pg_temp.id(401),2,pg_temp.id(n+2))::agent_team_actor
$$;
CREATE FUNCTION pg_temp.letter() RETURNS agent_team_letter LANGUAGE sql AS $$
 SELECT ROW(pg_temp.id(26000),pg_temp.id(26001),pg_temp.id(25020),'message',pg_temp.id(26002),
   NULL,NULL)::agent_team_letter
$$;
CREATE FUNCTION pg_temp.grant_mail(n integer, purpose text, mail agent_team_letter, allowed boolean)
RETURNS agent_team_mail_grant LANGUAGE sql AS $$
 SELECT ROW(pg_current_xact_id(),pg_temp.team_actor(n),pg_temp.id(26003),purpose,
   allowed,pg_temp.id(25010),mail)::agent_team_mail_grant
$$;
