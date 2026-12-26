-module(dream_agent_script_ffi).
-export([get_minimum_heap/0, execute/6, call/3, reply/2, count_calls/0]).

%% The worker inherits the node's minimum heap size at spawn.
get_minimum_heap() ->
    {min_heap_size, Words} = erlang:system_info(min_heap_size),
    Words.

%% Keep interpreter state and diagnostics in the sandbox. Only the
%% decoder's successful value crosses into the workflow.
execute(Source, {script_budget, Time, Work, Interval, Heap, Bytes}, Decode, Evidence, Host, Failure) ->
    Options = #{size => Heap, kill => true, include_shared_binaries => true},
    Flags = #{max_time => Time, max_reductions => Work, reduction_interval => Interval,
              max_string_size => {terminate,Bytes}, result_decoder => Decode,
              spawn_opts => [{max_heap_size,Options}]},
    try
        State = install(Host,Bytes,luerl_sandbox:init_workflow()),
        Reply = luerl_sandbox:run(Source,Flags,State),
        %% Unknown replies from incompatible optional interpreters also fail closed.
        case Reply of
            {error,{journal,Reason}} -> {error,Reason};
            _ -> finish(result(Reply,Time,Heap,Bytes,Evidence),Failure)
        end
    catch
        _:_ -> {error,Failure(interpreter_failed)}
    end.

finish({ok,_}=Success,_) -> Success;
finish({error,Issue},Failure) -> {error,Failure(Issue)}.

result({error,{host,Issue}},_,_,_,_) -> {error,Issue};
result({decoded,{ok,Value}},_,_,_,_) -> {ok,Value};
result({decoded,{error,_}},_,_,_,_) -> {error,invalid_script_result};
result({error,invalid_result},_,_,_,_) -> {error,invalid_script_result};
result({error,timeout},Time,_,_,_) -> {error,{time_limit,Time}};
result({error,{reductions,Used}},_,_,_,_) -> {error,{reduction_limit,Used}};
result({error,string_too_long},_,_,Bytes,_) -> {error,{string_too_long,Bytes}};
result({error,syntax_error},_,_,_,_) -> {error,invalid_lua};
result({error,script_error},_,_,_,_) -> {error,lua_error};
result({error,{killed,Pid}},_,Heap,_,Evidence) ->
    {error,termination(Pid,Heap,Evidence)}.

termination(_,_,none) -> worker_killed;
termination(Pid,Heap,{some,Lookup}) ->
    try Lookup(Pid) of
        confirmed_heap_stop -> {heap_limit,Heap};
        confirmed_cancellation -> script_cancelled;
        unconfirmed -> worker_killed
    catch
        _:_ -> worker_killed
    end.

install(none, _, State) -> State;
install({some,Host}, Bytes, State) ->
    Names = [<<"assign">>,<<"assign_all">>,<<"now">>,<<"note">>],
    lists:foldl(fun bind/2, State, [{Name,Host,Bytes} || Name <- Names]).

bind({Name,_,_}=Config, State) ->
    {ok,Next} = luerl:set_table_keys_dec([Name],{?MODULE,call,Config},State),
    Next.

call({Name,Host,Bytes},Args,Current) ->
    Data = try luerl:decode_list(Args,Current)
           catch _:_ -> invalid() end,
    Reply = dispatch({Host,Bytes},request(Name,Data)),
    luerl:encode_list(Reply,Current).

reply({Owner,Ref},Value) ->
    Owner ! {Ref,Value},
    nil.

request(<<"now">>,[]) -> script_time;
request(<<"note">>,[Text]) -> {script_note,text(Text)};
request(<<"assign">>,[Spec]) -> {script_single,spec(Spec)};
request(<<"assign_all">>,[Specs]) when is_list(Specs) ->
    {script_group,group(lists:keysort(1,Specs),1)};
request(_,_) -> invalid().

group([],_) -> [];
group([{N,Spec}|Rest],N) -> [spec(Spec)|group(Rest,N+1)];
group(_,_) -> invalid().

spec([_,_] = Pairs) ->
    case maps:from_list(Pairs) of
        #{<<"agent">> := Agent, <<"say">> := Say} -> {text(Agent),text(Say)};
        _ -> invalid()
    end;
spec(_) -> invalid().

text(B) when is_binary(B) ->
    case unicode:characters_to_binary(B) of
        B -> B;
        _ -> invalid()
    end;
text(_) -> invalid().

invalid() -> error({host,invalid_script_call}).

count_calls() ->
    case get({?MODULE,position}) of undefined -> 0; N -> N end.

dispatch({Host,Bytes},Request) ->
    Position = count_calls()+1,
    put({?MODULE,position},Position),
    Owner = self(),
    Ref = make_ref(),
    case Host(Position,Request,{Owner,Ref}) of
        {ok,{journal_problem,Reason}} -> error({journal,Reason});
        {ok,{script_outputs,Values}} -> outputs(Request,Values,Bytes);
        {ok,script_recorded} -> [];
        {ok,{script_value,Time}} -> [checked(Time,Bytes)];
        {ok,{script_job,Job}} when Job =/= Owner ->
            case luerl_sandbox:await_reply(Job,Ref) of
                {ok,{ok,Outputs}} -> outputs(Request,Outputs,Bytes);
                _ -> error({host,script_host_failed})
            end;
        {error,Problem} -> error({host,Problem});
        _ -> error({host,script_host_failed})
    end.

outputs({script_single,_},[One],Bytes) -> [checked(One,Bytes)];
outputs({script_group,Specs},Values,Bytes) when length(Specs) =:= length(Values) ->
    [[checked(V,Bytes) || V <- Values]];
outputs(_,_,_) -> error({host,script_host_failed}).

checked(Value,Bytes) when byte_size(Value) =< Bytes -> Value;
checked(_,_) -> error(string_too_long).
