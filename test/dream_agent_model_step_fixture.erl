-module(dream_agent_model_step_fixture).
-export([exchange/1, serialize/1]).

%% Only the isolated storage test speaks this line protocol.
exchange(Command) ->
    ok = io:format("~ts~n", [Command]),
    Line = io:get_line(""),
    true = is_list(Line) orelse is_binary(Line),
    unicode:characters_to_binary(string:trim(Line)).

%% Compare the complete synthetic request across VMs without decoding
%% arbitrary Erlang terms received on standard input.
serialize(Value) ->
    base64:encode(term_to_binary(Value, [deterministic])).
