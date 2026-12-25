#!/usr/bin/env escript
-mode(compile).

%% Exercise the host before trusting it with a workspace. Only the fixed
%% fixture program below may run. Never substitute an application command.
main([]) ->
    case os:type() =:= {unix, darwin} andalso
         filelib:is_regular("/usr/bin/sandbox-exec") andalso
         filelib:is_regular("/System/Library/Sandbox/Profiles/dyld-support.sb") of
        false ->
            io:format(standard_error, "Seatbelt unavailable on this host~n", []),
            halt(1);
        true ->
            {0, Path} = run_program("/usr/bin/mktemp", ["-d", "/private/tmp/dream-agent.XXXXXXXX"]),
            Root = string:trim(binary_to_list(Path)),
            "/private/tmp/dream-agent." ++ _ = Root,
            try
                check_workspace(Root)
            after
                ok = file:del_dir_r(Root)
            end,
            {error, enoent} = file:read_link_info(Root),
            io:format("Verified Seatbelt workspace permissions and cleanup~n")
    end.

check_workspace(Root) ->
    Base = filename:join(Root, "run workspace"),
    Output = filename:join(Base, "writes"),
    Other = filename:join(Root, "other run"),
    lists:foreach(fun(Directory) -> ok = file:make_dir(Directory) end, [Base, Output, Other]),
    Source = filename:join(Base, "input"),
    Config = filename:join(Base, "settings"),
    Private = filename:join(Other, "input"),
    ok = file:write_file(Source, <<"fixture">>),
    ok = file:write_file(Config, <<"immutable">>),
    ok = file:write_file(Private, <<"private">>),
    ok = file:make_symlink(Other, filename:join(Output, "other")),
    ok = file:make_symlink(Base, filename:join(Output, "parent")),
    Arguments = ["-D", "FIXTURE=" ++ Base, "-D", "OUTPUT=" ++ Output,
                 "-p", profile(), "/bin/cp"],
    Result = filename:join(Output, "result"),
    {0, <<>>} = run_copy(Arguments, Source, Result),
    {ok, <<"fixture">>} = file:read_file(Result),
    check_denial(Arguments, Source, Config),
    check_denial(Arguments, Source, filename:join(Output, "../blocked")),
    check_denial(Arguments, Source, filename:join(Output, "parent/blocked")),
    check_denial(Arguments, Source, filename:join(Output, "other/blocked")),
    check_denial(Arguments, Private, filename:join(Output, "copy")),
    {ok, <<"immutable">>} = file:read_file(Config),
    {ok, <<"private">>} = file:read_file(Private),
    {error, enoent} = file:read_link_info(filename:join(Base, "blocked")),
    {error, enoent} = file:read_link_info(filename:join(Other, "blocked")),
    {error, enoent} = file:read_link_info(filename:join(Output, "copy")).

%% A loader failure or missing file cannot establish a successful denial.
check_denial(Arguments, Source, Destination) ->
    case run_copy(Arguments, Source, Destination) of
        {1, Report} ->
            case binary:match(Report, <<"Operation not permitted">>) of
                nomatch -> error({unexpected_failure, Source, Destination, Report});
                _ -> ok
            end;
        Unexpected -> error({expected_denial, Source, Destination, Unexpected})
    end.

run_copy(Arguments, Source, Destination) ->
    run_program("/usr/bin/sandbox-exec", Arguments ++ [Source, Destination]).

run_program(Program, Arguments) ->
    Port = open_port({spawn_executable, Program},
                     [binary, exit_status, use_stdio, stderr_to_stdout,
                      {env, [{Name, false} || {Name, _} <- os:env()]},
                      {args, Arguments}]),
    collect_output(Port, []).

collect_output(Port, Parts) ->
    receive
        {Port, {data, Bytes}} -> collect_output(Port, [Bytes | Parts]);
        {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Parts))}
    end.

%% Apple supplies the private loader rules. Pass workspace paths as data.
profile() ->
    "(version 1)\n"
    "(deny default)\n"
    "(import \"dyld-support.sb\")\n"
    "(allow process-exec (literal \"/bin/cp\"))\n"
    "(allow file-read* file-map-executable (literal \"/bin/cp\")"
    " (subpath \"/usr/lib\") (subpath \"/System/Library\"))\n"
    "(allow file-read* (subpath (param \"FIXTURE\")))\n"
    "(allow file-write* (subpath (param \"OUTPUT\")))\n".
