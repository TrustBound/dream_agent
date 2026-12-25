-module(dream_agent_idle_ffi).
-export([hibernate/1]).

%% Only the dedicated worker enters here. Drop its stack and retain the
%% continuation until the mailbox wakes it. The driver consumes the signal.
hibernate(Continue) -> erlang:hibernate(erlang, apply, [Continue, []]).
