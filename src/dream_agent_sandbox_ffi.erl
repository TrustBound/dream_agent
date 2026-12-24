-module(dream_agent_sandbox_ffi).
-export([monitor_backend/1, start_backend/7, run_backend/2, stop_backend/1, start_owner/6, run_worker/4]).

-record(backend, {scope, resource, authorize, execute, close, check}).

%% Only the resource owner traps exits. Each operation is already admitted
%% by the caller's scheduler. The owner remains able to stop blocked work.
start_backend(Settings, Scope, Open, Authorize, Execute, Close, Check) ->
    Key = make_ref(),
    Backend = #backend{scope = Scope, authorize = Authorize, execute = Execute,
                       close = Close, check = Check},
    {Pid, Watch} = spawn_monitor(?MODULE, start_owner,
        [self(), Key, Settings, Scope, Open, Backend]),
    wait_for_reply(Pid, Watch, Key).

monitor_backend({Pid, _}) ->
    monitor(process, Pid).

run_backend(Handle, Request) ->
    run_command(Handle, {execute, Request}).

stop_backend({Pid, _} = Handle) ->
    Watch = monitor(process, Pid),
    Answer = run_command(Handle, stop),
    receive {'DOWN', Watch, process, Pid, _} -> Answer end.

run_command({Pid, Key}, Command) ->
    Token = make_ref(),
    Watch = monitor(process, Pid),
    Pid ! {Key, self(), Token, Command},
    wait_for_reply(Pid, Watch, Token).

wait_for_reply(Pid, Watch, Token) ->
    receive
        {Token, Answer} ->
            demonitor(Watch, [flush]),
            Answer;
        {'DOWN', Watch, process, Pid, {cleanup_failed, Failure}} ->
            {error, {sandbox_interrupted, {some, Failure}}};
        {'DOWN', Watch, process, Pid, Reason} when Reason =:= normal; Reason =:= noproc ->
            {error, {sandbox_interrupted, none}};
        {'DOWN', Watch, process, Pid, Reason} ->
            {error, {backend_crashed, Reason}}
    end.

start_owner(Caller, Key, Settings, Scope, Open, Backend) ->
    process_flag(trap_exit, true),
    Owner = monitor(process, Caller),
    case run_callback(Open, [Settings, Scope]) of
        {error, _} = Refusal ->
            Caller ! {Key, Refusal};
        {ok, Resource} ->
            Caller ! {Key, {ok, {self(), Key}}},
            run_session(Owner, Key, Backend#backend{resource = Resource}, #{})
    end.

run_session(Owner, Key, Backend, Active) ->
    receive
        {'DOWN', Owner, process, _, _} ->
            %% The lifetime owner is gone. A failed release must remain
            %% observable as a failed session to process monitors.
            case close_backend(Backend, Active) of
                {ok, nil} -> ok;
                {error, Reason} -> exit({cleanup_failed, Reason})
            end;
        {Key, Caller, Token, stop} ->
            Answer = close_backend(Backend, Active),
            Caller ! {Token, Answer};
        {Key, Caller, Token, {execute, Request}} ->
            Worker = spawn_link(?MODULE, run_worker, [self(), Key, Backend, Request]),
            run_session(Owner, Key, Backend, Active#{Worker => {Caller, Token}});
        {Key, Worker, {finished, Answer}} when is_map_key(Worker, Active) ->
            {{Caller, Token}, Rest} = maps:take(Worker, Active),
            receive {'EXIT', Worker, _Finished} -> ok end,
            Caller ! {Token, Answer},
            run_session(Owner, Key, Backend, Rest);
        {'EXIT', Worker, Reason} when is_map_key(Worker, Active) ->
            {{Caller, Token}, Rest} = maps:take(Worker, Active),
            Caller ! {Token, {error, {backend_crashed, Reason}}},
            run_session(Owner, Key, Backend, Rest)
    end.

run_worker(Parent, Key, Backend, Request) ->
    #backend{resource = Resource, scope = Scope, check = Check,
             authorize = Authorize, execute = Execute} = Backend,
    Answer = run_callback(Check, [Scope, Resource, Request, Authorize, Execute]),
    Parent ! {Key, self(), {finished, Answer}}.

run_callback(Function, Arguments) ->
    try apply(Function, Arguments)
    catch
        Class:Reason:Stack -> {error, {backend_crashed, {Class, Reason, Stack}}}
    end.

close_backend(#backend{resource = Resource, close = Close}, Active) ->
    maps:foreach(fun stop_worker/2, Active),
    run_callback(Close, [Resource]).

stop_worker(Worker, _) ->
    Watch = monitor(process, Worker),
    exit(Worker, kill),
    receive {'DOWN', Watch, process, Worker, _} -> ok end.
