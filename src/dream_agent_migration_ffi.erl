-module(dream_agent_migration_ffi).
-export([main/0, load_names/1, save_copy/2]).

%% Keep process exit and command line I/O outside the library interface.
main() ->
    Arguments = [unicode:characters_to_binary(A) || A <- init:get_plain_arguments()],
    case dream_agent@migration:run_command(Arguments) of
        {ok, Paths} -> lists:foreach(fun print_path/1, Paths), nil;
        {error, Failure} ->
            io:format(standard_error, "~ts~n", [dream_errors:get_message(Failure)]),
            erlang:halt(1)
    end.

print_path(Path) -> io:format("~ts~n", [Path]).

load_names(Folder) ->
    case file:list_dir(Folder) of
        {ok, Names} ->
            {ok, [unicode:characters_to_binary(Name) || Name <- Names,
                  not filelib:is_dir(filename:join(Folder, Name))]};
        {error, Reason} -> {error, {folder_not_read, Folder, atom_to_binary(Reason)}}
    end.

%% Resolve priv relative to the installed dependency, never the host project.
save_copy(Source, Destination) ->
    case code:priv_dir(dream_agent) of
        {error, Reason} -> {error, {package_not_found, atom_to_binary(Reason)}};
        Root ->
            Path = filename:join([Root, "migrations", Source]),
            copy_file(Path, Destination)
    end.

copy_file(Path, Destination) ->
    case file:read_file(Path) of
        {ok, Bytes} -> save_bytes(Destination, Bytes);
        {error, Reason} -> {error, {source_not_read, Path, atom_to_binary(Reason)}}
    end.

save_bytes(Destination, Bytes) ->
    case file:write_file(Destination, Bytes, [exclusive]) of
        ok -> {ok, nil};
        {error, Reason} ->
            {error, {destination_not_written, Destination, atom_to_binary(Reason)}}
    end.
