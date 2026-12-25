-module(dream_agent_batch_fixture).
-export([count_starts/2]).

%% Observe only the blocked coordinator. The trace barrier ensures the count
%% includes every spawn before its exit, without sleeps or polling.
count_starts(Coordinator, Release) ->
    1 = erlang:trace(Coordinator, true, [procs]),
    Monitor = monitor(process, Coordinator),
    Release(),
    receive
        {'DOWN', Monitor, process, Coordinator, _} ->
            Barrier = erlang:trace_delivered(Coordinator),
            collect(Coordinator, Barrier, 0)
    end.

collect(Coordinator, Barrier, Count) ->
    receive
        {trace, Coordinator, spawn, _, _} -> collect(Coordinator, Barrier, Count + 1);
        {trace, Coordinator, _, _} -> collect(Coordinator, Barrier, Count);
        {trace_delivered, Coordinator, Barrier} -> Count
    end.
