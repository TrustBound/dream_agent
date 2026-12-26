-module(dream_agent_skill_ffi).
-export([valid_name/1]).

%% Match Unicode letters and numbers including scripts without letter case.
%% The caller has already normalized the name and checked its length.
valid_name(Name) ->
    re:run(Name, "\\A[\\p{L}\\p{N}]+(?:-[\\p{L}\\p{N}]+)*\\z", [unicode, {capture, none}]) =:= match.
