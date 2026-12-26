-module(dream_agent_lua_ffi).
-export([init_workflow/0]).

%% Start from a new interpreter for every workflow. Do this before binding
%% host functions or evaluating any script. Resource controls belong to the
%% runner and must be installed separately before accepting model input.
init_workflow() ->
    Globals = [io, file, os, package, load, loadfile, require, dofile,
               loadstring, print],
    Paths = [['_G', Key] || Key <- Globals] ++
            [['_G', math, random], ['_G', math, randomseed]],
    luerl:gc(lists:foldl(fun remove_path/2, luerl:init(), Paths)).

remove_path(Path, State) ->
    {ok, Next} = luerl:set_table_keys_dec(Path, nil, State),
    Next.
