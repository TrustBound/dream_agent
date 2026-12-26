-module(dream_agent_memory_ffi).
-export([run/3, valid_heap/1, word_size/0, evidence/2, execute/4, watch/2]).

%% A reply and monitor identify one attempt. Never leak a handler's
%% exception or infer heap enforcement from an ambiguous kill signal.
run(Words, Operation, Input) ->
    Owner = self(),
    Ref = make_ref(),
    Heap = #{size => Words, kill => true, include_shared_binaries => true},
    {Worker,Watch} = spawn_opt(?MODULE, execute, [Owner,Ref,Operation,Input],
                               [monitor, {max_heap_size,Heap}]),
    receive
        {Ref,Value} ->
            demonitor(Watch,[flush]),
            {ok,Value};
        {'DOWN',Watch,process,Worker,killed} -> {error,{killed,Worker}};
        {'DOWN',Watch,process,Worker,_} -> {error,failed}
    end.

execute(Owner, Ref, Operation, Input) ->
    spawn(?MODULE, watch, [Owner,self()]),
    %% Do not start work if the caller was lost before the monitor ran.
    try
        true = is_process_alive(Owner),
        Value = Operation(Input),
        Owner ! {Ref,Value}
    catch _:_ -> ok
    end.

watch(Owner, Worker) ->
    Parent = monitor(process,Owner),
    Job = monitor(process,Worker),
    receive
        {'DOWN',Parent,process,Owner,_} -> exit(Worker,kill);
        {'DOWN',Job,process,Worker,_} -> ok
    end.

word_size() -> erlang:system_info({wordsize,internal}).

%% Validate the flag on a fresh, empty process. Neither the caller's flags
%% nor a second copy of the VM's integer representation enter the contract.
valid_heap(Words) ->
    {min_heap_size, Minimum} = erlang:system_info(min_heap_size),
    Words >= Minimum andalso supports(Words).

supports(Words) ->
    try spawn_opt(erlang,self,[],[monitor,{max_heap_size,Words}]) of
        {Pid,Ref} ->
            receive {'DOWN',Ref,process,Pid,_} -> true end
    catch error:badarg -> false
    end.

evidence(none,_) -> unconfirmed;
evidence({some,Lookup},Worker) ->
    try Lookup(Worker)
    catch _:_ -> unconfirmed
    end.
