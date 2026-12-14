-module(supernova_exception_guard_ffi).
-export([run/1, attempt/1]).

%% Run a zero-arity fun, converting any exception into a typed error.
run(Fun) ->
    try Fun(), {ok, nil}
    catch
        Class:Reason:Stack ->
            {error, unicode:characters_to_binary(
                io_lib:format("~p:~p~n~p", [Class, Reason, Stack]))}
    end.

%% The same boundary for work that returns a value: a crash becomes an error
%% instead of a silent process that never answers.
attempt(Fun) ->
    try {ok, Fun()}
    catch
        Class:Reason:Stack ->
            {error, unicode:characters_to_binary(
                io_lib:format("~p:~p~n~p", [Class, Reason, Stack]))}
    end.
