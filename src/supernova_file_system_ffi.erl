-module(supernova_file_system_ffi).
-include_lib("kernel/include/file.hrl").
-export([read_text/1, edit_text/3, workspace_write/2]).
-define(TEXT_LIMIT, 1048576).
-export([read_file/1, write_file/2, write_file_atomic/2, list_dir/1, ensure_dir/1, append_file/2,
         delete_file/1, file_exists/1, find_files/2, plain_argv/0]).

%% Every call here is raw: it runs in the caller's process, with no
%% file_server round trip and no io server process (PRD-P, P-06). Under load
%% the file_server is one process for the whole VM.
read_file(Path) ->
  case file:read_file(Path, [raw]) of
    {ok, Binary} -> {ok, Binary};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

write_file(Path, Content) ->
  case file:write_file(Path, Content, [raw]) of
    ok -> {ok, nil};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

list_dir(Path) ->
  case supernova_rawfs:list_dir(Path) of
    {ok, Files} -> {ok, [unicode:characters_to_binary(F) || F <- Files]};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

ensure_dir(Path) ->
  case supernova_rawfs:ensure_dir(Path) of
    ok -> {ok, nil};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

%% Write to a temporary file next to Path, then rename over it: a reader sees
%% the old content or the new, never a truncated file. The temporary name is
%% unique, so two writers never share it.
write_file_atomic(Path, Content) ->
  Tmp = iolist_to_binary([Path, ".tmp-",
                          integer_to_list(erlang:unique_integer([positive]))]),
  case file:write_file(Tmp, Content, [raw]) of
    ok ->
      case supernova_rawfs:rename(Tmp, Path) of
        ok -> {ok, nil};
        {error, Reason} ->
          _ = supernova_rawfs:delete(Tmp),
          {error, list_to_binary(file:format_error(Reason))}
      end;
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

append_file(Path, Content) ->
  case file:write_file(Path, Content, [append, raw]) of
    ok -> {ok, nil};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

delete_file(Path) ->
  case supernova_rawfs:delete(Path) of
    ok -> {ok, nil};
    {error, enoent} -> {ok, nil};
    {error, Reason} -> {error, list_to_binary(file:format_error(Reason))}
  end.

file_exists(Path) ->
  {ok, supernova_rawfs:exists(Path)}.

find_files(Directory0, Pattern0) ->
    Directory = to_list(Directory0),
    Pattern = to_list(Pattern0),
    case supernova_rawfs:is_dir(Directory) of
        true -> [list_to_binary(Path) || Path <- filelib:wildcard(filename:join(Directory, Pattern))];
        false -> []
    end.

to_list(Value) when is_binary(Value) -> binary_to_list(Value);
to_list(Value) when is_list(Value) -> Value.

plain_argv() ->
    [list_to_binary(Arg) || Arg <- init:get_plain_arguments()].

%% Pages, searches and edits operate on a single, bounded regular file.
%% Check parents too: the policy authorized a path, not a symlink target.
plain_path(Path) ->
    Parent = filename:dirname(Path),
    case Parent =:= Path orelse plain_path(Parent) of
        false -> false;
        true ->
            case file:read_link_info(Path, [raw]) of
                {ok, #file_info{type = symlink}} -> false;
                {ok, _} -> true;
                {error, enoent} -> true;
                _ -> false
            end
    end.

read_text(Path) ->
    case plain_path(filename:absname(Path)) of
        false -> {error, <<"Inaccessible path or symbolic link">>};
        true -> regular_text(Path)
    end.

regular_text(Path) ->
    case file:read_link_info(Path, [raw]) of
        {ok, #file_info{type = regular, size = Size}} when Size > ?TEXT_LIMIT ->
            {error, <<"File exceeds 1 MiB">>};
        {ok, #file_info{type = regular}} ->
            case file:open(Path, [read, raw, binary]) of
                {ok, File} ->
                    try
                        case file:read(File, ?TEXT_LIMIT + 1) of
                            eof -> {ok, <<>>};
                            {ok, Data} -> check_text(Data);
                            {error, Why} -> file_error(Why)
                        end
                    after file:close(File) end;
                {error, Why} -> file_error(Why)
            end;
        {ok, _} -> {error, <<"Expected a regular file">>};
        {error, Why} -> file_error(Why)
    end.

check_text(Data) when byte_size(Data) > ?TEXT_LIMIT ->
    {error, <<"File exceeds 1 MiB">>};
check_text(Data) ->
    case binary:match(Data, <<0>>) =:= nomatch andalso
         unicode:characters_to_binary(Data) =:= Data of
        true -> {ok, Data};
        false -> {error, <<"Expected UTF-8 text without NUL bytes">>}
    end.

%% Serialize edits and full writes to the same workspace path on this VM.
%% Publish a complete file in one rename, retaining its permission bits.
locked_path(Path, Work) ->
    Absolute = filename:absname(Path),
    Key = filename:join([P || P <- filename:split(Absolute), P =/= <<".">>]),
    global:trans({{workspace_file, Key}, self()}, fun() ->
        case plain_path(Absolute) of
            true -> Work();
            false -> {error, <<"Inaccessible path or symbolic link">>}
        end
    end, [node()]).

workspace_write(Path, Content) ->
    locked_path(Path, fun() ->
        case ensure_dir(filename:dirname(Path)) of
            {ok, nil} -> publish(Path, Content);
            Error -> Error
        end
    end).

edit_text(Path, Old, New) ->
    locked_path(Path, fun() ->
        case regular_text(Path) of
            {ok, Data} -> replace_once(Path, Data, Old, New);
            Error -> Error
        end
    end).

replace_once(Path, Data, Old, New) ->
    case binary:match(Data, Old) of
        nomatch -> {error, <<"old_text not found; read the current file">>};
        {Start, Len} ->
            %% Start one byte later so that overlapping occurrences count.
            Scope = {Start + 1, byte_size(Data) - Start - 1},
            case binary:match(Data, Old, [{scope, Scope}]) of
                nomatch ->
                    <<Before:Start/binary, _:Len/binary, After/binary>> = Data,
                    case check_text(<<Before/binary, New/binary, After/binary>>) of
                        {ok, Updated} -> publish(Path, Updated);
                        Error -> Error
                    end;
                _ -> {error, <<"old_text matches more than once">>}
            end
    end.

publish(Path, Content) ->
    case file:read_link_info(Path, [raw]) of
        {ok, #file_info{type = regular, mode = Mode}} ->
            publish(Path, Content, Mode band 8#777);
        {error, enoent} -> publish(Path, Content, 8#600);
        {ok, _} -> {error, <<"Expected a regular file">>};
        {error, Why} -> file_error(Why)
    end.

publish(Path, Content, Mode) ->
    Tmp = <<Path/binary, ".tmp-", (binary:encode_hex(crypto:strong_rand_bytes(12)))/binary>>,
    case file:open(Tmp, [write, raw, binary, exclusive]) of
        {ok, File} ->
            try
                Write = try
                    case file:write_file_info(Tmp, #file_info{mode = Mode}, [raw]) of
                        ok -> file:write(File, Content);
                        Failure -> Failure
                    end
                after file:close(File) end,
                case Write of
                    ok ->
                        case supernova_rawfs:rename(Tmp, Path) of
                            ok -> {ok, nil};
                            {error, Why} -> file_error(Why)
                        end;
                    {error, Why} -> file_error(Why)
                end
            after supernova_rawfs:delete(Tmp) end;
        {error, Why} -> file_error(Why)
    end.

file_error(Reason) -> {error, list_to_binary(file:format_error(Reason))}.
