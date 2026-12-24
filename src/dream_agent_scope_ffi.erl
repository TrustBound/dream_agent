-module(dream_agent_scope_ffi).
-export([start_scope/2, stop_root/1]).

%% The supervisor calls this factory on every registry start. Only the
%% supervisor PID is published. OTP fails startup if the join exits.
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
