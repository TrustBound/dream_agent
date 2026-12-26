-module(dream_agent_batch_ffi).
-export([run/6, coordinate/8, execute/5]).

%% Only the coordinator traps exits. The caller receives a tagged answer
%% or the matching monitor signal, never the exits of the tool workers.
run(Jobs, Capacity, Context, Execute, Store, Defer) ->
    Token = make_ref(),
    {Pid, Monitor} = spawn_monitor(?MODULE, coordinate,
        [self(), Token, Jobs, Capacity, Context, Execute, Store, Defer]),
    receive
        {Token, Records} ->
            demonitor(Monitor, [flush]),
            {ok, Records};
        {'DOWN', Monitor, process, Pid, Reason} ->
            {error, Reason}
    end.

-record(batch, {owner, caller, token, capacity, context, execute, store, defer}).

coordinate(Owner, Token, Jobs, Capacity, Context, Execute, Store, Defer) ->
    process_flag(trap_exit, true),
    Monitor = monitor(process, Owner),
    Batch = #batch{owner = Monitor, caller = Owner, token = Token, capacity = Capacity,
                   context = Context, execute = Execute, store = Store, defer = Defer},
    Records = advance(Batch, Jobs, 0, #{}, #{}, ready),
    Owner ! {Token, Records}.

%% A write is a barrier. A finished read releases its slot immediately.
%% If a result could not be stored, collect already running work and
%% return every untouched proposal without starting any more.
advance(_, [], _, Active, Done, _) when map_size(Active) =:= 0 ->
    [Value || {_, Value} <- lists:keysort(1, maps:to_list(Done))];
advance(Batch, [{_, _, Job} | Rest], Index, Active, Done, held) ->
    Record = (Batch#batch.defer)(Job),
    advance(Batch, Rest, Index + 1, Active, Done#{Index => Record}, held);
advance(Batch, [{Read, Words, Job} | Rest], Index, Active, Done, ready)
  when map_size(Active) =:= 0; Read, map_size(Active) < Batch#batch.capacity ->
    %% Store may have blocked while the caller exited. Its DOWN message
    %% can still be queued when another slot becomes available.
    case is_process_alive(Batch#batch.caller) of
        false -> stop_workers(Active);
        true -> ok
    end,
    Heap = #{size => Words, kill => true, include_shared_binaries => true},
    Pid = spawn_opt(?MODULE, execute,
        [self(), Batch#batch.token, Batch#batch.execute, Job, Batch#batch.context], [link,{max_heap_size,Heap}]),
    Mode = case Read of true -> ready; false -> writing end,
    advance(Batch, Rest, Index + 1, Active#{Pid => {Index, Job, Words}}, Done, Mode);
advance(Batch, Jobs, Index, Active, Done, Mode) ->
    #batch{owner = Owner, token = Token, store = Store, context = Context} = Batch,
    {Worker, Outcome} = receive
        {'DOWN', Owner, process, _, _} -> stop_workers(Active);
        {Token, Pid, Value} when is_map_key(Pid, Active) -> {Pid, {ok, Value}};
        {'EXIT', Pid, Reason} when is_map_key(Pid, Active) -> {Pid, {error, Reason}}
    end,
    {{Position, Job, Words}, Running} = maps:take(Worker, Active),
    {Continue, Record} = Store(Job, classify(Outcome, Worker, Words), Context),
    Next = case Continue andalso Mode =/= held of true -> ready; false -> held end,
    advance(Batch, Jobs, Index, Running, Done#{Position => Record}, Next).

%% A handler may trap linked exits. Stop the active batch workers directly
%% before exiting. A remote effect may already need reconciliation.
classify({error,killed}, Pid, Words) -> {error,{terminated,Pid,Words}};
classify({error,Reason}, _, _) -> {error,{crashed,Reason}};
classify(Reply, _, _) -> Reply.

stop_workers(Active) ->
    lists:foreach(fun stop_worker/1, maps:keys(Active)),
    exit(owner_down).

stop_worker(Pid) ->
    exit(Pid, kill).

execute(Parent, Token, Execute, Job, Context) ->
    Value = Execute(Job, Context),
    Parent ! {Token, self(), Value},
    %% A completed read must not leave an unconsumed EXIT signal behind.
    unlink(Parent).
