-module(dream_agent_hedge_ffi).
-export([run/4, coordinate/6, execute/6, guard/2]).

-record(call, {id, candidate, events, tag, ready, observer, pid, watch, result}).
-record(race, {owner, timer, execute, select, reconcile}).

run(First, Second, Control, Execute) ->
    Ref = make_ref(),
    {Pid, Watch} = spawn_monitor(?MODULE, coordinate,
        [self(), Ref, First, Second, Control, Execute]),
    receive
        {Ref, Result} -> demonitor(Watch, [flush]), {finished, Result};
        {'DOWN', Watch, process, Pid, _} -> failed
    end.

%% Keep unchecked deltas in a short lived mailbox. The coordinator
%% serializes output and expiry, including timers fired during startup.
coordinate(Caller, Ref, First, Second, {hedge_control, Arm, Select, Reconcile}, Execute) ->
    Owner = monitor(process, Caller),
    {subject, _, Timer} = Signal = gleam@erlang@process:new_subject(),
    Race = #race{owner=Owner, timer=Timer, execute=Execute,
                 select=Select, reconcile=Reconcile},
    try
        Result = case Arm(Signal) of
            {ok, nil} ->
                true = is_process_alive(Caller),
                watch(start(candidate(First), Race), candidate(Second), Race);
            {error, _} = Error -> Error
        end,
        Caller ! {Ref, Result}
    catch _:_ -> ok
    end.

candidate({Id, Candidate}) ->
    {subject, _, Tag} = Events = gleam@erlang@process:new_subject(),
    {subject, _, Ready} = Observer = gleam@erlang@process:new_subject(),
    #call{id=Id, candidate=Candidate, events=Events, tag=Tag, ready=Ready, observer=Observer}.

start(#call{candidate=Input, events=Events, observer=Observer, tag=Tag}=Call, #race{execute=Execute}) ->
    {Pid, Watch} = spawn_monitor(?MODULE, execute, [self(), Tag, Input, Events, Observer, Execute]),
    Call#call{pid=Pid, watch=Watch}.

execute(Parent, Tag, Input, Events, Observer, Execute) ->
    spawn(?MODULE, guard, [Parent, self()]),
    try
        true = is_process_alive(Parent),
        Result = Execute(Input, Events, Observer),
        Parent ! {done, Tag, Result}
    catch _:_ -> ok
    end.

%% A trapped exit cannot detach a provider after the caller disappears.
guard(Parent, Worker) ->
    Owner = monitor(process, Parent),
    Task = monitor(process, Worker),
    receive
        {'DOWN', Owner, process, Parent, _} -> exit(Worker, kill);
        {'DOWN', Task, process, Worker, _} -> ok
    end.

watch(#call{tag=A,ready=AR,result=RA}=First, #call{tag=B,ready=BR,pid=Pid,result=RB}=Second, #race{timer=T,owner=Owner}=Race) ->
    receive
        {'DOWN', Owner, process, _, _} -> exit(normal);
        {T, nil} when Pid =:= undefined -> watch(First, start(Second, Race), Race);
        {A, _} when RA =:= undefined -> choose(First, Second, Race);
        {B, _} when RB =:= undefined -> choose(Second, First, Race);
        {AR, nil} when RA =:= undefined -> choose(First, Second, Race);
        {BR, nil} when RB =:= undefined -> choose(Second, First, Race);
        {done, A, Result} -> finish(First#call{result=Result}, Second, Race, primary);
        {done, B, Result} -> finish(Second#call{result=Result}, First, Race, secondary);
        {'DOWN', _, process, _, _} -> exit(normal)
    end.

finish(#call{watch=Watch}=Done, Other, Race, Side) ->
    demonitor(Watch, [flush]),
    continue(Done, Other, Race, Side).

continue(#call{result=R}, #call{pid=undefined}, _, primary) -> {ok, {no_output,R,none}};
continue(Done, #call{result=undefined}=Other, Race, primary) -> watch(Done, Other, Race);
continue(Done, #call{result=undefined}=Other, Race, secondary) -> watch(Other, Done, Race);
continue(#call{result=A}, #call{result=B}, _, primary) -> {ok, {no_output,A,{some,B}}};
continue(#call{result=B}, #call{result=A}, _, secondary) -> {ok, {no_output,A,{some,B}}}.

choose(#call{id=Id}=Winner, Other, #race{select=Select, reconcile=Reconcile}=Race) ->
    case Select(Id, other_id(Other)) of
        {ok, nil} ->
            case cancel(Other, Reconcile) of
                {ok, nil} -> selected(Winner, Race);
                {error, _} = Error -> Error
            end;
        {error, _} = Error -> Error
    end.

other_id(#call{pid=undefined}) -> none;
other_id(#call{id=Id}) -> {some, Id}.

cancel(#call{pid=undefined}, _) -> {ok, nil};
cancel(#call{pid=Pid, watch=Watch, result=undefined, id=Id}, Reconcile) ->
    exit(Pid, kill),
    receive {'DOWN', Watch, process, Pid, _} -> Reconcile(Id) end;
cancel(#call{id=Id}, Reconcile) -> Reconcile(Id).

selected(#call{id=Id,tag=Tag,result=undefined}, _) ->
    receive
        {done, Tag, Result} -> {ok, {selected,Id,Result}};
        {'DOWN', _, process, _, _} -> exit(normal)
    end.
