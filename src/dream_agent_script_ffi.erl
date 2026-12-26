-module(dream_agent_script_ffi).
-export([get_minimum_heap/0, execute/4]).

%% The worker inherits the node's minimum heap size at spawn.
get_minimum_heap() ->
    {min_heap_size, Words} = erlang:system_info(min_heap_size),
    Words.

%% Keep interpreter state and diagnostics in the sandbox. Only the
%% decoder's successful value crosses into the workflow.
execute(Source, {script_budget, Time, Work, Interval, Heap, Bytes}, Decode, Evidence) ->
    Options = #{size => Heap, kill => true, include_shared_binaries => true},
    Flags = #{max_time => Time, max_reductions => Work, reduction_interval => Interval,
              max_string_size => {terminate,Bytes}, result_decoder => Decode,
              spawn_opts => [{max_heap_size,Options}]},
    try
        State = luerl_sandbox:init_workflow(),
        Reply = luerl_sandbox:run(Source,Flags,State),
        %% Unknown replies from incompatible optional interpreters also fail closed.
        result(Reply,Time,Heap,Bytes,Evidence)
    catch
        _:_ -> {error,interpreter_failed}
    end.

result({decoded,{ok,Value}},_,_,_,_) -> {ok,Value};
result({decoded,{error,_}},_,_,_,_) -> {error,invalid_script_result};
result({error,invalid_result},_,_,_,_) -> {error,invalid_script_result};
result({error,timeout},Time,_,_,_) -> {error,{time_limit,Time}};
result({error,{reductions,Used}},_,_,_,_) -> {error,{reduction_limit,Used}};
result({error,string_too_long},_,_,Bytes,_) -> {error,{string_too_long,Bytes}};
result({error,syntax_error},_,_,_,_) -> {error,invalid_lua};
result({error,script_error},_,_,_,_) -> {error,lua_error};
result({error,{killed,Pid}},_,Heap,_,Evidence) ->
    {error,termination(Pid,Heap,Evidence)}.

termination(_,_,none) -> worker_killed;
termination(Pid,Heap,{some,Lookup}) ->
    try Lookup(Pid) of
        confirmed_heap_stop -> {heap_limit,Heap};
        confirmed_cancellation -> script_cancelled;
        unconfirmed -> worker_killed
    catch
        _:_ -> worker_killed
    end.
