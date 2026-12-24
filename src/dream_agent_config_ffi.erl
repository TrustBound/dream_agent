-module(dream_agent_config_ffi).
-export([local_contract/2]).

%% Retain a heterogeneous binding and its codecs without inspecting them.
%% The only operation on this private pair is local equality in the registry.
local_contract(Binding, Definition) -> {Binding, Definition}.
