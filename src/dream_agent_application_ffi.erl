-module(dream_agent_application_ffi).
-export([identify/1]).

%% Gleam emits both public and private named functions as local funs.
%% Even an anonymous function without captures has a generated name.
identify(Function) ->
    {module, Module} = erlang:fun_info(Function, module),
    {name, Name} = erlang:fun_info(Function, name),
    {env, Captures} = erlang:fun_info(Function, env),
    identity(Module, atom_to_binary(Name), Captures).

identity(_, _, [_|_]) -> none;
identity(_, <<"-",_/binary>>, []) -> none;
identity(Module, Name, []) -> {some,{handler,atom_to_binary(Module),Name}}.
