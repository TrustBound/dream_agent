-module(dream_agent_rpc_ffi).
-export([parse_document/1]).

%% gleam_json's object decoder collapses repeated fields. Inspect decoded
%% names before insertion, including escapes, using OTP's decoder hooks.
parse_document(Bytes) ->
    Decoder = #{object_start => fun start_object/1,
                object_push => fun add_field/3,
                object_finish => fun finish_object/2},
    try json:decode(Bytes, nil, Decoder) of
        {Document, nil, <<>>} -> {ok, Document};
        {_, _, _Trailing} -> {error, invalid_document}
    catch
        throw:repeated_member -> {error, repeated_member};
        error:unexpected_end -> {error, invalid_document};
        error:{invalid_byte, _} -> {error, invalid_document};
        error:{unexpected_sequence, _} -> {error, invalid_document}
    end.

start_object(_) -> #{}.

add_field(Key, _, Map) when is_map_key(Key, Map) -> throw(repeated_member);
add_field(Key, Value, Map) -> Map#{Key => Value}.

finish_object(Map, Outer) -> {Map, Outer}.
