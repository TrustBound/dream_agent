-module(dream_agent_recording_ffi).
-export([load_bytes/1, save_bytes/2, apply_secrets/2]).

load_bytes(Path) ->
    case file:read_file(Path) of
        {ok, Data} -> {ok, Data};
        {error, Reason} -> {error, atom_to_binary(Reason)}
    end.

save_bytes(Path, Data) ->
    case file:write_file(Path, Data) of
        ok -> {ok, nil};
        {error, Reason} -> {error, atom_to_binary(Reason)}
    end.

%% Only decode bytes produced by the neutral encoder. The caller validates
%% the protected document against the recording schema before writing it.
apply_secrets(Document, Secrets) ->
    try
        Value = protect(json:decode(Document), Secrets),
        {ok, iolist_to_binary(json:encode(Value))}
    catch
        throw:key_conflict -> {error, nil}
    end.

protect(Value, Secrets) when is_binary(Value) ->
    dream_agent@protection:remove_secrets(Value, Secrets);
protect(Value, Secrets) when is_list(Value) ->
    [protect(Item, Secrets) || Item <- Value];
protect(Value, Secrets) when is_map(Value) ->
    {_, Fields} = maps:fold(fun protect_field/3, {Secrets, #{}}, Value),
    Fields;
protect(Value, _) -> Value.

protect_field(Key, Field, {Secrets, Fields}) ->
    Safe = protect(Key, Secrets),
    case is_map_key(Safe, Fields) of
        true -> throw(key_conflict);
        false -> {Secrets, Fields#{Safe => protect(Field, Secrets)}}
    end.
