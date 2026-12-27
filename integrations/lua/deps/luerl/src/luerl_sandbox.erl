%% Copyright (c) 2013-2025 Robert Virding
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.

%% File    : luerl_sandbox.erl
%% Authors : Tyler Butchart
%% Purpose : Reduction limiting luerl sandbox.

-module(luerl_sandbox).

-include("luerl.hrl").

?MODULEDOC( """
Sandboxed execution environment for Luerl with reduction counting.
This module provides a way to run Lua code with controlled execution,
limiting the number of reductions (computational steps) to prevent
excessive resource consumption.

The `ControlFlags` is a map or keyword list which can contain the
following fields
```
    #{max_time => MaxTime,              % 100 msecs
      max_reductions => MaxReds,        % none
      reduction_interval => Interval,   % required with MaxReds
      max_string_size => MaxSize,       % none
      result_decoder => Decoder,        % optional unary function
      spawn_opts => SpawnOpts}          % []
```
When using a reduction budget, supply `reduction_interval` in whole
milliseconds from 1 through 4294967295. The interval only controls
sampling. Replies, exits and the time deadline wake the caller directly.
Invalid intervals exit with `badarg` before any script starts.

A trusted `result_decoder` receives the complete list of decoded Lua
results inside the monitored worker. The reply is `{decoded,Value}`.
Syntax, Lua and decoder failures return `{error,syntax_error}`,
`{error,script_error}` and `{error,invalid_result}` without the interpreter
state. On a killed exit the decoded path returns `{error,{killed,Pid}}`
so the host can correlate an independent termination record. Omit the
decoder for the original result and state.

A trusted host function can use `await_reply/2` to exclude a wait for
a monitored external job from MaxTime. Dispatch and reply processing
still count. The host owns the external job's deadline and cancellation.
Ordinary blocking host calls remain timed.

`MaxReds` limits the number of reductions (default no max) and
`MaxTime` (default 100 msecs) limits the maximum time to run the
string. `MaxSize` limits the size in bytes of a string the Lua code
can build (default no max); building a longer string with `..`,
`string.rep`, `string.format`, `string.gsub`, `table.concat` or
`os.date` generates a Lua error which `pcall` can catch. The limit is
kept in the returned `LuaState`. Use `{terminate, MaxSize}` instead of
a number to end the sandbox with `{error,string_too_long}` even under
Lua's `pcall`. Workflow workers stop when their calling process exits. `SpawnOpts` are spawn options to the
process running the evaluation. The default values are shown as
comments. Any other fields are ignored.
""").

-export([init/0,init/1,init/2,init_workflow/0,await_reply/2,
         run/1,run/2,run/3,run/4,run/5]).

-define(LUERL_GLOBAL, '_G').
-define(SANDBOXED_VALUE, sandboxed).
-define(SANDBOXED_GLOBALS, [
        [?LUERL_GLOBAL, io],
        [?LUERL_GLOBAL, file],
        [?LUERL_GLOBAL, os, execute],
        [?LUERL_GLOBAL, os, exit],
        [?LUERL_GLOBAL, os, getenv],
        [?LUERL_GLOBAL, os, remove],
        [?LUERL_GLOBAL, os, rename],
        [?LUERL_GLOBAL, os, tmpname],
        [?LUERL_GLOBAL, package],
        [?LUERL_GLOBAL, load],
        [?LUERL_GLOBAL, loadfile],
        [?LUERL_GLOBAL, require],
        [?LUERL_GLOBAL, dofile],
        [?LUERL_GLOBAL, load],
        [?LUERL_GLOBAL, loadfile],
        [?LUERL_GLOBAL, loadstring]
    ]).

%% The controlflags for controlling the execition.

-type controlflags() :: #{atom() := term()} | [{atom(),term()}].

-type sandboxtable() :: [[atom()]].

-define(MAX_TIME, 100).

%% Define IS_MAP/1 macro for is_map/1 bif.
-ifdef(HAS_MAPS).
-define(IS_MAP(T), is_map(T)).
-else.
-define(IS_MAP(T), false).
-endif.

?DOC( """
Create a new Luerl state with the standard sandboxing.
""").

-spec init() -> LuaState when
      LuaState :: luerlstate().

init() ->
  init(luerl:init()).

?DOC( """
Create a fresh workflow state without ambient time, randomness, output
or module loading. Removed globals are Lua nil. Register only approved
host functions after initialization. This does not impose resource limits
or remove effects introduced by the host itself.
""").
-spec init_workflow() -> luerlstate().

init_workflow() ->
    Paths = [[?LUERL_GLOBAL, Key] || Key <- [io, file, os, package, load,
                                             loadfile, require, dofile,
                                             loadstring, print]] ++
            [[?LUERL_GLOBAL, math, random], [?LUERL_GLOBAL, math, randomseed]],
    State = luerl:gc(lists:foldl(fun clear_workflow_path/2, luerl:init(), Paths)),
    State#luerl{private=maps:put({?MODULE,workflow}, true, State#luerl.private)}.

clear_workflow_path(Path, State) ->
    {ok, Next} = luerl:set_table_keys_dec(Path, nil, State),
    Next.

%% init([, State|TablePaths[, TablePaths]]) -> State

?DOC( """
Take an existing Luerl state and run the default sandboxing on it. Or
create a new Luerl state and run a sandboxing table on it.
""").

-spec init(LuaState) -> LuaState when LuaState :: luerlstate() ;
          (TablePaths) -> LuaState when
      LuaState :: luerlstate(),
      TablePaths :: sandboxtable().

init(TablePaths) when is_list(TablePaths) ->
  init(luerl:init(), TablePaths);
init(St) ->
  init(St, ?SANDBOXED_GLOBALS).

?DOC( """
Take an existing Luerl state and run the `TablePaths` on it to control the sandboxing.
""").

-spec init(LuaState, TablePaths) -> LuaState when
      LuaState :: luerlstate(),
      TablePaths :: [[atom()]].

init(St, []) -> luerl:gc(St);
init(St0, [Path|Tail]) ->
  {ok,St1} = luerl:set_table_keys_dec(Path, ?SANDBOXED_VALUE, St0),
  init(St1, Tail).

%% The default flags for running the sandboxed process.
default_flags() ->
    [{max_time, ?MAX_TIME},
     {max_reductions, none},
     {max_string_size, none},
     {spawn_opts, []}].

%% run(String|Binary) -> {Term,State} | {error,Term}.
%% run(String|Binary, State) -> {Term,State} | {error,Term}.
%% run(String|Binary, Flags, State) -> {Term,State} | {error,Term}.
%%  The new interface.

?DOC( """
Run the Lua expression controlled by the default `ControlFlags` in a
new `LuaState` with the default sandboxing.
""").

-spec run(Expression) -> {Reply,LuaState} when
      Expression :: string(),
      LuaState :: luerlstate(),
      Reply :: {ok,Result,LuaState} | Error,
      Result :: luerldata(),
      Error :: term().

run(S) ->
  run(S, init()).

?DOC( """
Run the Lua expression controlled by the default `ControlFlags` in the
`LuaState`.
""").

-spec run(Expression, LuaState) -> {Reply,LuaState} when
      Expression :: string(),
      LuaState :: luerlstate(),
      Reply :: {ok,Result,LuaState} | Error,
      Result :: luerldata(),
      Error :: term().

run(S, St) ->
   do_run(S, default_flags(), St).

?DOC( """
Run the Lua expression controlled by the `ControlFlags` in the `LuaState`.
""").

-spec run(Expression, ControlFlags, LuaState) -> {Reply,LuaState} when
      Expression :: string(),
      ControlFlags :: controlflags(),
      LuaState :: luerlstate(),
      Reply :: {ok,Result,LuaState} | Error,
      Result :: luerldata(),
      Error :: term().

%% The new interface.
run(S, Flags, St) when ?IS_MAP(Flags) ->
    run(S, maps:to_list(Flags), St);
run(S, Flags, #luerl{}=St) when is_list(Flags) ->
    do_run(S, Flags ++ default_flags(), St);

%% The old interface.
run(S, St, MaxR) when is_integer(MaxR) ->
    run(S, St, MaxR, []);
run(S, St, Flags) when is_list(Flags) ->
    run(S, St, 0, Flags).

%% run(String|Binary|Form[, State[, MaxReductions|Flags[, Flags[, Timeout]]]]) -> {Term,State}|{error,Term}
%%  This is the old interface which still works.

?DOC( """
run(String, LuaState, MaxReds, SpawnOpts)
""").
?DOC( #{deprecated => "Use `run/3`" } ).

run(S, St, MaxR, Flags) ->
    run(S, St, MaxR, Flags, ?MAX_TIME).

?DOC( """
run(String, LuaState, MaxReds, SpawnOpts, Timeout)
""").
?DOC( #{deprecated => "Use `run/3`" } ).

run(S, St, 0, Opts, MaxT) ->
    %% Need to get the old no reductions to the new no reductions.
    run(S, St, none, Opts, MaxT);
run(S, St, MaxR, Opts, MaxT) ->
    %% Preserve the existing cadence of the deprecated positional interface.
    Flags = [{max_time,MaxT},{max_reductions,MaxR},{spawn_opts,Opts},
             {reduction_interval,?MAX_TIME}],
    do_run(S, Flags, St).

do_run(S, Flags, St0) ->
    MaxT = proplists:get_value(max_time, Flags),
    Opts = proplists:get_value(spawn_opts, Flags),
    MaxS = proplists:get_value(max_string_size, Flags, none),
    {St,Action} = case MaxS of
        {terminate,N} when is_integer(N) -> {max_string_size(N, St0),terminate};
        _ -> {max_string_size(MaxS, St0),lua_error}
    end,
    Budget = reduction_budget(proplists:get_value(max_reductions, Flags),
                              proplists:get_value(reduction_interval, Flags)),
    Decoder = proplists:get_value(result_decoder, Flags, none),
    (Decoder =:= none orelse is_function(Decoder,1)) orelse exit(badarg),
    Ref = make_ref(),
    {Runner,Monitor} = start(self(), Ref, S, Opts, St, Action, Decoder),
    Result = case Budget of
        none -> wait_time(Runner, Monitor, Ref, deadline(MaxT));
        {MaxR,Interval} ->
            wait_reductions(Runner, Monitor, Ref, MaxR, Interval, deadline(MaxT))
    end,
    case Result of
        {error,killed} when Decoder =/= none -> {error,{killed,Runner}};
        _ -> Result
    end.

reduction_budget(none, undefined) -> none;
reduction_budget(MaxR, Interval)
  when is_integer(Interval), Interval > 0, Interval =< 4294967295 ->
    case MaxR of
        none -> none;
        N when is_integer(N), N > 0 -> {N,Interval};
        _ -> exit(badarg)
    end;
reduction_budget(_, _) -> exit(badarg).

%% max_string_size(MaxSize, State) -> State.
%%  Set the max string size in the state.

max_string_size(none, St) -> St#luerl{max_string_size=none};
max_string_size(MaxS, St) when is_integer(MaxS), MaxS >= 0 ->
    St#luerl{max_string_size=MaxS};
max_string_size(_, _) -> exit(badarg).

%% A monitor inside an active interpreter cannot interrupt a blocking
%% host call. The guard is linked to the worker, never to the caller.
watch_owner(Parent, Worker) ->
    Owner = monitor(process, Parent),
    Job = monitor(process, Worker),
    receive
        {'DOWN',Owner,process,Parent,_} -> exit(Worker,kill);
        {'DOWN',Job,process,Worker,_} -> ok
    end.

decode_result(Reply, none) -> Reply;
decode_result({ok,Values,State}, Decoder) ->
    try {decoded,Decoder(luerl:decode_list(Values,State))}
    catch _:_ -> {error,invalid_result}
    end;
decode_result({error,_,_}, _) -> {error,syntax_error};
decode_result({lua_error,_,_}, _) -> {error,script_error}.

start(Parent, Ref, S, Opts, St, Action, Decoder) ->
    spawn_opt(fun() ->
        case maps:get({?MODULE,workflow}, St#luerl.private, false) of
            true ->
                Worker = self(),
                spawn_link(fun() -> watch_owner(Parent,Worker) end),
                is_process_alive(Parent) orelse exit(owner_down);
            false -> ok
        end,
        put({?MODULE,clock}, {Parent,Ref}),
        put({?MODULE,string_action}, Action),
        try
            Reply = decode_result(luerl:do(S, St), Decoder),
            erlang:send(Parent, {Ref, Reply})
        catch
            error:Reason ->
                erlang:send(Parent, {Ref, {error, Reason}})
        end
     end, [monitor|Opts]).

%% deadline(MaxTime) -> Deadline.
%%  The monotonic time in msecs when max_time is up.
deadline(infinity) -> infinity;
deadline(MaxT) -> erlang:monotonic_time(millisecond) + MaxT.

%% Only a trusted host can wait for a job. Do not run a callback while
%% the clock is stopped. A fresh reference must identify each request.
?DOC("""
Wait for {Tag, Value} from an external job in a sandbox host function.
The job must send its reply directly to the runner. Returns {ok, Value}
or {error, Reason} if the monitored job exits before replying.
""").
-spec await_reply(pid(), reference()) -> {ok,term()} | {error,term()}.
await_reply(Job, Tag) when is_pid(Job), is_reference(Tag), Job =/= self() ->
    case get({?MODULE,clock}) of
        {Parent,Ref} ->
            Owner = monitor(process, Parent),
            Watch = monitor(process, Job),
            Parent ! {Ref,pause,erlang:monotonic_time(millisecond)},
            try
                receive
                    {Tag, Value} -> {ok,Value};
                    {'DOWN',Watch,process,Job,Reason} -> {error,Reason};
                    {'DOWN',Owner,process,Parent,_} -> exit(owner_down)
                end
            after
                Parent ! {Ref,resume,erlang:monotonic_time(millisecond)},
                demonitor(Watch,[flush]),
                demonitor(Owner,[flush])
            end;
        undefined -> error(badarg)
    end.

wait_time(Runner, Monitor, Ref, Deadline) ->
    Wait = case Deadline of
               infinity -> infinity;
               _ -> max(0, Deadline - erlang:monotonic_time(millisecond))
           end,
    receive_response(Runner, Monitor, Ref, none, Deadline, Wait).

wait_reductions(Runner, Monitor, Ref, MaxR, Interval, Deadline) ->
    case process_info(Runner, reductions) of
        undefined ->
            %% Ordered signals include any final clock events before DOWN.
            receive_response(Runner, Monitor, Ref, none, Deadline, infinity);
        {reductions, R} when R >= MaxR ->
            stop_runner(Runner, Monitor, Ref, {reductions, R});
        {reductions, _} ->
            receive_response(Runner, Monitor, Ref, {MaxR,Interval}, Deadline,
                             sample_wait(Deadline, Interval))
    end.

sample_wait(infinity, Interval) -> Interval;
sample_wait(Deadline, Interval) ->
    max(0, min(Interval, Deadline - erlang:monotonic_time(millisecond))).

expired(infinity) -> false;
expired(Deadline) -> erlang:monotonic_time(millisecond) >= Deadline.

receive_response(Runner, Monitor, Ref, Budget, Deadline, Wait) ->
    receive
        {Ref, Reply} ->
            erlang:demonitor(Monitor, [flush]),
            Reply;
        {'DOWN', Monitor, process, Runner, Reason} ->
            {error, Reason};
        {Ref,pause,Start} when Deadline =/= infinity, Start >= Deadline ->
            stop_runner(Runner, Monitor, Ref, timeout);
        {Ref,pause,Start} ->
            receive
                {Ref,resume,End} ->
                    Next = case Deadline of
                               infinity -> infinity;
                               _ -> Deadline + (End - Start)
                           end,
                    continue_run(Runner, Monitor, Ref, Budget, Next);
                {'DOWN', Monitor, process, Runner, Reason} ->
                    {error,Reason}
            end
    after Wait ->
        case expired(Deadline) of
            true -> stop_runner(Runner, Monitor, Ref, timeout);
            false -> continue_run(Runner, Monitor, Ref, Budget, Deadline)
        end
    end.

continue_run(Runner, Monitor, Ref, none, Deadline) ->
    wait_time(Runner, Monitor, Ref, Deadline);
continue_run(Runner, Monitor, Ref, {MaxR,Interval}, Deadline) ->
    wait_reductions(Runner, Monitor, Ref, MaxR, Interval, Deadline).

stop_runner(Runner, Monitor, Ref, Reason) ->
    exit(Runner, kill),
    drain_runner(Runner, Monitor, Ref),
    {error, Reason}.

%% A reply may already be in flight when the limit wins. The monitored
%% worker sends it before exiting. Leave all unrelated messages untouched.
drain_runner(Runner, Monitor, Ref) ->
    receive
        {Ref, _, _} -> drain_runner(Runner, Monitor, Ref);
        {Ref, _} -> drain_runner(Runner, Monitor, Ref);
        {'DOWN', Monitor, process, Runner, _} -> ok
    end.
