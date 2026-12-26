%% Exercise the pinned fork through its public API. The fork owns the
%% initializer, worker monitoring, mailbox isolation and allocation checks.
-module(dream_agent_lua_tests).
-include_lib("eunit/include/eunit.hrl").

removed_paths_test() ->
    %% Exclude cold compiler module loading from the permissions check.
    %% Discard the fixture state before exercising the monitored runner.
    {ok, _, _} = luerl:load(<<"return true">>, luerl_sandbox:init_workflow()),
    ?assert(check_globals()).
unavailable_calls_test() -> ?assert(check_calls()).
approved_host_test() -> ?assert(check_host()).
fresh_state_test() -> ?assert(check_fresh_state()).

%% The workflow runner must require an explicit work-check interval.
%% The fixture uses the same control values as the fork's own tests.
work_interval_test() ->
    State = luerl_sandbox:init_workflow(),
    Flags = #{max_time => 2000, max_reductions => 1000000000},
    ?assertExit(badarg, luerl_sandbox:run(<<"return 1">>, Flags, State)),
    ?assertMatch({ok,[1],_}, luerl_sandbox:run(<<"return 1">>,
                 Flags#{reduction_interval => 4294967295}, State)).

%% Reuse the fork's boundary fixture, independent of production policy.
string_control_test() ->
    Fresh = luerl_sandbox:init_workflow(),
    Flags = #{max_string_size => 1024},
    ?assertMatch({ok,[1024],_}, luerl_sandbox:run(<<"return #string.rep('ab',512)">>, Flags, Fresh)),
    ?assertMatch({lua_error,string_too_long,_},
                 luerl_sandbox:run(<<"return #string.rep('x',1025)">>, Flags, Fresh)).

check_globals() ->
    Script = <<"return os, io, file, require, load, loadfile, loadstring, "
               "dofile, package, print, math.random, math.randomseed">>,
    run(Script, luerl_sandbox:init_workflow()) =:=
        [nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil].

check_calls() ->
    Script = <<"local function denied(f) return not pcall(f) end "
               "return denied(function() os.time() end), "
               "denied(function() os.date() end), "
               "denied(function() os.clock() end), "
               "denied(function() math.random() end), "
               "denied(function() math.randomseed(1) end), "
               "denied(function() print('unexpected') end)">>,
    run(Script, luerl_sandbox:init_workflow()) =:= [true,true,true,true,true,true].

check_host() ->
    run(<<"return approved_echo(math.abs(-7)), _G.os, _G.print">>, with_host()) =:= [7,nil,nil].

check_fresh_state() ->
    [true] = run(<<"private_value = 7 return approved_echo(true)">>, with_host()),
    run(<<"return private_value, approved_echo">>, luerl_sandbox:init_workflow()) =:= [nil,nil].

with_host() ->
    Fresh = luerl_sandbox:init_workflow(),
    {ok, Bound} = luerl:set_table_keys_dec([<<"approved_echo">>], fun echo/1, Fresh),
    Bound.

echo([Value]) -> [Value].

run(Script, State) ->
    {ok, Values, _} = luerl_sandbox:run(Script, #{}, State),
    Values.

%% The job takes longer than the script budget. Only the explicit
%% monitored reply wait is excluded. Reuse the fork's timing fixture.
child_reply_test() ->
    State = luerl_sandbox:init_workflow(),
    {ok,Bound} = luerl:set_table_keys_dec([<<"child">>], fun child/1, State),
    Flags = #{max_time => 200, max_reductions => 1000000000,
              reduction_interval => 4294967295},
    ?assertMatch({ok,[8],_}, luerl_sandbox:run(<<"return child()+1">>, Flags, Bound)).

child([]) ->
    Caller = self(),
    Tag = make_ref(),
    Job = spawn(fun reply/0),
    Job ! {Caller,Tag},
    {ok,Value} = luerl_sandbox:await_reply(Job, Tag),
    [Value].

reply() ->
    receive
        {Caller,Tag} ->
            receive after 1000 -> Caller ! {Tag,7} end
    end.
