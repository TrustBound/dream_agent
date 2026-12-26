-module(dream_agent_script_ffi).
-export([get_minimum_heap/0]).

%% The worker inherits the node's minimum heap size at spawn.
get_minimum_heap() ->
    {min_heap_size, Words} = erlang:system_info(min_heap_size),
    Words.
