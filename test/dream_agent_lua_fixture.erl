-module(dream_agent_lua_fixture).
-export([check_globals/0, check_calls/0, check_host/0, check_fresh_state/0]).

check_globals() ->
    Script = <<"return os, io, file, require, load, loadfile, loadstring, "
               "dofile, package, print, math.random, math.randomseed">>,
    run(Script, dream_agent_lua_ffi:init_workflow()) =:=
        [nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil].

check_calls() ->
    Script = <<"local function denied(f) return not pcall(f) end "
               "return denied(function() os.time() end), "
               "denied(function() os.date() end), "
               "denied(function() os.clock() end), "
               "denied(function() math.random() end), "
               "denied(function() math.randomseed(1) end), "
               "denied(function() print('unexpected') end)">>,
    run(Script, dream_agent_lua_ffi:init_workflow()) =:= [true,true,true,true,true,true].

check_host() ->
    run(<<"return approved_echo(math.abs(-7)), _G.os, _G.print">>, with_host()) =:= [7,nil,nil].

check_fresh_state() ->
    [true] = run(<<"private_value = 7 return approved_echo(true)">>, with_host()),
    run(<<"return private_value, approved_echo">>, dream_agent_lua_ffi:init_workflow()) =:= [nil,nil].

with_host() ->
    Fresh = dream_agent_lua_ffi:init_workflow(),
    {ok, Bound} = luerl:set_table_keys_dec([<<"approved_echo">>], fun echo/1, Fresh),
    Bound.

echo([Value]) -> [Value].

run(Script, State) ->
    {ok, Values, _} = luerl:do_dec(Script, State),
    Values.
