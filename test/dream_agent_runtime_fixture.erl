-module(dream_agent_runtime_fixture).
-export([crash_registry/1, wake_hibernating/1, rescue/1, read_with_link/1, report_version/2, release_owner/2, await_release/0, restart_registry/1, stop_host/1,
         registry_shutdown/1, schema_reader/1, read_version/1,
         restart_under_stale_schema/2]).

%% Observe the OTP link from the schema reader's parent process. Never open
%% the runtime handle or depend on the private layout of a Gleam value.
release_owner(Parent, Owner) ->
    {links, [Root]} = process_info(Parent, links),
    Monitor = monitor(process, Root),
    Owner ! release,
    receive {'DOWN', Monitor, process, Root, normal} -> nil end.

await_release() ->
    receive release -> nil end.

runtime(Host) ->
    [{_, Root, supervisor, _}] = supervisor:which_children(Host),
    Root.

registry_shutdown(Host) ->
    Root = runtime(Host),
    [{Id, _, worker, _}] = supervisor:which_children(Root),
    {ok, #{shutdown := Milliseconds}} = supervisor:get_childspec(Root, Id),
    Milliseconds.

restart_registry(Host) ->
    Root = runtime(Host),
    [{Id, _, worker, _}] = supervisor:which_children(Root),
    ok = supervisor:terminate_child(Root, Id),
    {ok, _} = supervisor:restart_child(Root, Id),
    nil.

stop_host(Host) ->
    ok = gen_server:stop(Host),
    nil.

schema_reader(Version) ->
    Table = ets:new(versions, [set, protected]),
    true = ets:insert(Table, {installed, Version}),
    Table.

read_version(Table) -> ets:lookup_element(Table, installed, 2).

restart_under_stale_schema(Host, Table) ->
    [{Id, _, supervisor, _}] = supervisor:which_children(Host),
    ok = supervisor:terminate_child(Host, Id),
    true = ets:insert(Table, {installed, read_version(Table) - 1}),
    {error, {init_failed, Message}} = supervisor:restart_child(Host, Id),
    true = ets:delete(Table),
    Message.

%% A reader can use a short-lived linked process. Wait for its exit before
%% returning, so the parent already has its exit signal when the root starts.
read_with_link(Version) ->
    {Pid, Ref} = spawn_opt(?MODULE, report_version, [self(), Version], [link, monitor]),
    receive {Pid, Value} -> ok end,
    receive {'DOWN', Ref, process, Pid, normal} -> Value end.

report_version(Parent, Version) ->
    Parent ! {self(), Version}.

%% Keep the caller alive to inspect its next snapshot after unwinding.
rescue(Work) ->
    try Work() of
        Value -> {ok, Value}
    catch
        error:Reason -> {error, Reason}
    end.

%% The test observes the actual BEAM state before sending the wake signal.
wake_hibernating(Pid) ->
    case process_info(Pid, current_function) of
        {current_function, {erlang, hibernate, 3}} -> Pid ! release, true;
        undefined -> false;
        _ -> erlang:yield(), wake_hibernating(Pid)
    end.

%% A manual supervisor:restart_child does not exercise intensity. Kill
%% the real registry and observe either the next child or root shutdown.
crash_registry(Host) ->
    Root = runtime(Host),
    [{_, Worker, worker, _}] = supervisor:which_children(Root),
    Ref = monitor(process, Root),
    Child = monitor(process, Worker),
    exit(Worker, kill),
    receive {'DOWN', Child, process, Worker, killed} -> ok end,
    observe_registry(Root, Worker, Ref).

observe_registry(Root, Worker, Ref) ->
    try supervisor:which_children(Root) of
        [{_, Next, worker, _}] when is_pid(Next), Next =/= Worker ->
            demonitor(Ref, [flush]),
            true;
        _ -> observe_registry(Root, Worker, Ref)
    catch
        exit:_ ->
            receive {'DOWN', Ref, process, Root, Reason} -> shutdown = Reason end,
            false
    end.
