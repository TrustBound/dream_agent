BEGIN;
SET LOCAL ROLE fixture_credentials;
SELECT agent_use_mcp_principal('red','lee');
SELECT pg_temp.verify((SELECT consumed_in IS NOT NULL AND consumed_in<>pg_current_xact_id()
 AND browser_session=pg_temp.id(47001) AND binding_ref=pg_temp.id(47002) AND payload_ref=pg_temp.id(47003)
 FROM agent_mcp_sign_ins WHERE organization='red' AND sign_in_id=pg_temp.id(47000)),
 'recover the original sign-in consumption without its secrets');
SELECT pg_temp.reject('SELECT agent_consume_mcp_state(pg_temp.state_check())','55000');
SELECT pg_temp.reject('UPDATE agent_mcp_sign_ins SET consumed_in=NULL','23514');
SELECT pg_temp.reject('UPDATE agent_mcp_sign_ins SET consumed_in=pg_current_xact_id()','23514');
COMMIT;
\echo Verified sign-in receipt and replay refusal after reconnect
