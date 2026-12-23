-module(dream_agent_protection_ffi).
-export([apply_patterns/2]).

%% Match byte intervals in the original UTF-8 field. Each compiled
%% pattern is a nonempty literal. Replacing one at a time could expose
%% the end of a longer token, or part of a second overlapping token.
apply_patterns(Text, Patterns) ->
    Groups = [find_matches(Text, Pattern, 0, []) || Pattern <- Patterns],
    case lists:merge(Groups) of
        [] -> Text;
        Matches -> iolist_to_binary(build_parts(Text, Matches, 0, []))
    end.

%% Continue at the next byte so a token that overlaps itself is covered.
%% A UTF-8 literal can only start on a code point boundary.
find_matches(Text, Pattern, Offset, Parts) ->
    case binary:match(Text, Pattern, [{scope, {Offset, byte_size(Text) - Offset}}]) of
        nomatch -> lists:reverse(Parts);
        {Start, Length} ->
            find_matches(Text, Pattern, Start + 1, [{Start, Start + Length} | Parts])
    end.

build_parts(Text, [{Start, End} | Rest], Offset, Parts) when Start < Offset ->
    build_parts(Text, Rest, max(Offset, End), Parts);
build_parts(Text, [{Start, End} | Rest], Offset, Parts) ->
    Prefix = binary:part(Text, Offset, Start - Offset),
    build_parts(Text, Rest, End, [<<"[secret]">>, Prefix | Parts]);
build_parts(Text, [], Offset, Parts) ->
    lists:reverse([binary:part(Text, Offset, byte_size(Text) - Offset) | Parts]).
