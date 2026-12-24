-module(dream_agent_hook_ffi).
-export([run/3]).

%% Keep a failed callback from continuing into an authorization.
run(Check, Request, Services) ->
    try Check(Request, Services) of
        Reply -> {ok, Reply}
    catch
        Kind:Reason:Stack -> {error, {Kind, Reason, Stack}}
    end.
