-module(instalar_test_ffi).
-export([sandbox/0, cleanup/1, write_exec/3, write_file/3, link_tools/2, run/4, read_log/1]).

%% PRD-W: instalar.sh runs in tests with a PATH that holds only fake
%% commands and a few read-only tools. Nothing it calls can touch the host:
%% a command not faked is simply not found.

sandbox() ->
    %% Unique across runs too: a directory left by an earlier run would
    %% bring its fake commands along.
    %% Short, so the paths the script prints stay under 100 columns.
    Dir = filename:join(["/tmp", "sni-" ++
        string:lowercase(integer_to_list(erlang:system_time(microsecond), 36)) ++ "-" ++
        integer_to_list(erlang:unique_integer([positive]))]),
    _ = file:del_dir_r(Dir),
    ok = filelib:ensure_dir(filename:join([Dir, "bin", "x"])),
    ok = filelib:ensure_dir(filename:join([Dir, "files", "x"])),
    list_to_binary(Dir).

cleanup(Dir) ->
    _ = file:del_dir_r(Dir),
    nil.

write_exec(Dir, Name, Body) ->
    Path = filename:join([Dir, "bin", Name]),
    ok = file:write_file(Path, ["#!/bin/bash\n", Body, "\n"]),
    ok = file:change_mode(Path, 8#755),
    nil.

write_file(Dir, Name, Body) ->
    Path = filename:join([Dir, "files", Name]),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, Body),
    unicode:characters_to_binary(Path).

%% Read-only tools the script may use for real.
link_tools(Dir, Tools) ->
    lists:foreach(fun(Tool) ->
        case os:find_executable(binary_to_list(Tool)) of
            false -> ok;
            Real -> file:make_symlink(Real, filename:join([Dir, "bin", Tool]))
        end
    end, Tools),
    nil.

run(Dir, Args, Env, Input) ->
    Bin = binary_to_list(filename:join([Dir, "bin"])),
    Vars = [{"PATH", Bin} | [{binary_to_list(K), binary_to_list(V)} || {K, V} <- Env]],
    %% The script runs inside the sandbox: whatever a fake command writes
    %% in the current directory stays there, never in the repository.
    {ok, Cwd} = file:get_cwd(),
    Script = filename:join([Cwd, "scripts", "instalar", "instalar.sh"]),
    Port = open_port({spawn_executable, "/bin/bash"},
                     [{args, [Script | [binary_to_list(A) || A <- Args]]},
                      {cd, binary_to_list(filename:join([Dir, "files"]))},
                      {env, Vars}, exit_status, stderr_to_stdout, binary, use_stdio, hide]),
    case Input of
        <<>> -> ok;
        _ -> port_command(Port, Input)
    end,
    collect(Port, <<>>).

collect(Port, Acc) ->
    receive
        {Port, {data, Data}} -> collect(Port, <<Acc/binary, Data/binary>>);
        {Port, {exit_status, Status}} -> {Status, Acc}
    after 20000 ->
        catch port_close(Port),
        {-1, <<Acc/binary, "\n[timeout]">>}
    end.

read_log(Path) ->
    case file:read_file(Path) of
        {ok, Data} -> Data;
        {error, _} -> <<>>
    end.
