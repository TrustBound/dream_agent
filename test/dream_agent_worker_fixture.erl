-module(dream_agent_worker_fixture).
-export([inspect/1, hold/1, allocate/1, byte_size_of_words/1, impossible/0]).
inspect(_) ->
    {max_heap_size,#{size:=Words,kill:=true,include_shared_binaries:=true}} =
        process_info(self(),max_heap_size),
    Words.
hold(Input) ->
    true=garbage_collect(),
    byte_size(Input).
allocate(N) ->
    Values=lists:seq(1,N),
    true=garbage_collect(),
    length(Values).
byte_size_of_words(Words) -> erlang:system_info({wordsize,internal})*Words.
impossible() -> 1 bsl (erlang:system_info({wordsize,internal})*8).
