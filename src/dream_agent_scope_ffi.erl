-module(dream_agent_scope_ffi).
-export([start_scope/2, stop_root/1, run_activity/6, get_snapshots/4]).

%% The supervisor calls this factory on every registry start. The
%% root group publishes its supervisor PID. OTP fails startup if the join exits.
start_scope(Scope, Group) ->
    case pg:start_link(Scope) of
        {ok, Registry} ->
            ok = pg:join(Scope, Group, self()),
            {ok, Registry};
        {error, Reason} -> {error, Reason}
    end.

%% Do not resolve the name again after a replacement has claimed it.
stop_root(Pid) ->
    try gen_server:stop(Pid) of
        ok -> {ok, nil}
    catch
        exit:Reason -> {error, Reason}
    end.

%% Advertise only opaque keys in pg. The scoped, sanitized row belongs to
%% the worker and vanishes on exit. An operator never receives a mailbox.
run_activity(Scope, Group, Root, Organization, Activity, Work) ->
    Table = ets:new(dream_agent_activity, [set, protected]),
    Key = {live_run, Root, Table},
    try
        true = ets:insert(Table, {Organization, Activity}),
        case catch pg:join(Scope, Key, self()) of
            ok ->
                try
                    case pg:get_local_members(Scope, Group) of
                        [Root] -> {ok, Work()};
                        _ -> {error, nil}
                    end
                after
                    %% A stopped scope already discarded its memberships.
                    catch pg:leave(Scope, Key, self())
                end;
            _ -> {error, nil}
        end
    after
        ets:delete(Table)
    end.

get_snapshots(Scope, Group, Root, Organization) ->
    try pg:which_groups(Scope) of
        Groups ->
            case pg:get_local_members(Scope, Group) of
                [Root] ->
                    {ok, [Snapshot ||
                        {live_run, Owner, Table} = Key <- Groups,
                        Owner =:= Root,
                        Worker <- pg:get_local_members(Scope, Key),
                        Snapshot <- snapshot(Table, Worker, Organization)]};
                _ -> {error, nil}
            end
    catch
        error:badarg -> {error, nil}
    end.

%% A worker may finish between enumeration and inspection. Match its own
%% table and the exact organization before reading process measurements.
snapshot(Table, Worker, Organization) ->
    Owner = catch ets:info(Table, owner),
    Rows = Owner =:= Worker andalso (catch ets:lookup(Table, Organization)),
    case Rows of
        [{Organization, Activity}] ->
            Stats = process_info(Worker, [memory, message_queue_len, reductions]),
            [{Activity, atom_to_binary(node()), Bytes, Waiting, Work} ||
                [{memory, Bytes}, {message_queue_len, Waiting}, {reductions, Work}] <- [Stats]];
        _ -> []
    end.
