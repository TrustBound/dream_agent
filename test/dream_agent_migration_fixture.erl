-module(dream_agent_migration_fixture).
-export([prepare_package/1, make_read_only/1, restore_access/1, copied_paths/1]).

%% The code path changes only in a disposable child VM. Keep the loaded
%% entry point, but simulate an absent or incomplete installed dependency.
prepare_package(Scenario) ->
    {module, dream_agent@migration} = code:ensure_loaded(dream_agent@migration),
    {module, dream_agent_migration_ffi} = code:ensure_loaded(dream_agent_migration_ffi),
    prepare_path(Scenario).

prepare_path(normal) -> nil;
prepare_path(missing_package) ->
    true = code:del_path(dream_agent),
    nil;
prepare_path({missing_source, Folder}) ->
    Empty = filename:join([binary_to_list(Folder), "dream_agent", "ebin"]),
    ok = filelib:ensure_path(Empty),
    true = code:replace_path(dream_agent, filename:absname(Empty)),
    nil.

make_read_only(Folder) ->
    ok = file:change_mode(Folder, 8#500),
    nil.

restore_access(Folder) ->
    ok = file:change_mode(Folder, 8#700),
    nil.

copied_paths(Folder) ->
    {ok, Names} = file:list_dir(Folder),
    unicode:characters_to_binary([[Folder, "/", Name, "\n"] || Name <- lists:sort(Names),
                                filename:extension(Name) =:= ".sql"]).
