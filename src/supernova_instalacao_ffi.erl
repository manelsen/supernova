-module(supernova_instalacao_ffi).
-export([random_hex/1, write_private/2, write_public/2, read_line/1, halt/1]).

%% PRD-W, W-05: the installer's secrets and files.

random_hex(Bytes) ->
    list_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= crypto:strong_rand_bytes(Bytes)]).

%% A file only its owner reads: created with mode 600 before anything is
%% written in it, so the secrets are never readable by others, not even
%% for a moment.
write_private(Path, Content) ->
    _ = file:delete(Path),
    case file:open(Path, [write, exclusive, binary]) of
        {ok, Fd} ->
            Result = case file:change_mode(Path, 8#600) of
                ok -> file:write(Fd, Content);
                Error -> Error
            end,
            ok = file:close(Fd),
            case Result of
                ok -> {ok, nil};
                {error, Reason} -> {error, list_to_binary(io_lib:format("~p", [Reason]))}
            end;
        {error, Reason} ->
            {error, list_to_binary(io_lib:format("~p", [Reason]))}
    end.

halt(Code) ->
    erlang:halt(Code).

%% supernova.yaml has no secret, and the container reads it as another
%% user: readable by all (644).
write_public(Path, Content) ->
    case file:write_file(Path, Content) of
        ok ->
            case file:change_mode(Path, 8#644) of
                ok -> {ok, nil};
                {error, Reason} -> {error, list_to_binary(io_lib:format("~p", [Reason]))}
            end;
        {error, Reason} -> {error, list_to_binary(io_lib:format("~p", [Reason]))}
    end.

%% The question on its own line, then the answer: what a screen reader
%% reads best. Error at the end of the input.
read_line(Prompt) ->
    ok = io:setopts(standard_io, [{encoding, unicode}]),
    io:format("~ts~n", [Prompt]),
    case io:get_line("") of
        eof -> {error, nil};
        {error, _} -> {error, nil};
        Line -> {ok, string:trim(unicode:characters_to_binary(Line), trailing, "\r\n")}
    end.
