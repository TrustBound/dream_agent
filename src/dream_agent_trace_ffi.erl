-module(dream_agent_trace_ffi).
-export([run_scope/4]).

%% A work exception must unwind the scope without giving the adapter any
%% private cause, stack frames or arguments. Preserve the exception for the caller.
run_scope(Work, Nested, Finish, Handle) ->
    try Work(Nested) of
        Result ->
            Finish(Handle, element(1, Result) =:= ok),
            Result
    catch
        Kind:Reason:Stack ->
            Finish(Handle, false),
            erlang:raise(Kind, Reason, Stack)
    end.
