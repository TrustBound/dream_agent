-module(dream_agent_hook_ffi).
-export([run/3, run_private/3]).

%% Keep a failed callback from continuing into an authorization.
run(Check, Request, Services) ->
    try Check(Request, Services) of
        Reply -> {ok, Reply}
    catch
        Kind:Reason:Stack -> {error, {Kind, Reason, Stack}}
    end.

%% The callback arguments and exception stack may include a credential.
%% Only its typed success or a reason-free private failure may cross.
run_private(Check, Request, Services) ->
    try Check(Request, Services) of
        {ok, _} = Reply -> Reply;
        {error, nil} -> {error, nil}
    catch _:_ -> {error, nil}
    end.
