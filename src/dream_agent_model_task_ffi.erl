-module(dream_agent_model_task_ffi).
-export([run/4, stop/1, coordinate/6, execute/4]).

%% The caller waits only on this invocation. A private stop capability
%% addresses the coordinator, never the worker or a registered run name.
run(Input, Execute, Started, Publish) ->
    Reply = make_ref(),
    {Pid, Watch} = spawn_monitor(?MODULE, coordinate,
        [self(), Reply, Input, Execute, Started, Publish]),
    receive
        {Reply, Result} ->
            demonitor(Watch, [flush]),
            Result;
        {'DOWN', Watch, process, Pid, _} -> task_failed
    end.

stop({Pid, Key}) ->
    Pid ! {Key, stop},
    nil.

coordinate(Caller, Reply, Input, Execute, Started, Publish) ->
    Owner = monitor(process, Caller),
    Key = make_ref(),
    %% An invalid receiver must not leave a detached provider operation.
    try
        %% A hook clock must confirm registration before any callback.
        case Publish(Started, {self(), Key}) of
            nil -> ok;
            {ok, nil} -> ok;
            {error, nil} -> exit(normal)
        end,
        true = is_process_alive(Caller)
    catch _:_ -> exit(normal)
    end,
    Job = make_ref(),
    {Pid, Watch} = spawn_monitor(?MODULE, execute, [self(), Job, Execute, Input]),
    receive
        {'DOWN', Owner, process, Caller, _} -> terminate_worker(Pid, Watch);
        {Key, stop} ->
            terminate_worker(Pid, Watch),
            Caller ! {Reply, interrupted};
        {Job, Value} -> Caller ! {Reply, {delivered, Value}};
        {'DOWN', Watch, process, Pid, _} -> Caller ! {Reply, task_failed}
    end.

terminate_worker(Pid, Watch) ->
    exit(Pid, kill),
    receive {'DOWN', Watch, process, Pid, _} -> ok end.

execute(Parent, Job, Execute, Input) ->
    %% Never forward an exception carrying private request arguments.
    try Execute(Input) of
        Value -> Parent ! {Job, Value}
    catch _:_ -> ok
    end.
