-module(supernova_fenix_logger).
-export([instalar/1, registrar/2, quedas/0, limpar/0, motivo/1, parar/1]).
-export([log/2]).

%% The memory of the Fênix (PRD Fênix, E2-02 and E2-03; RFC, section 5).
%%
%% A handler of the Erlang `logger` that keeps the last supervisor reports
%% of the Fênix tree, so the `main` can say what fell when the tree takes it
%% down. The supervisors of the tree are known by pid: `registrar/2` walks
%% the started tree once and writes down each supervisor and the names of
%% its children. Reports of any other supervisor are ignored.

-define(HANDLER, supernova_fenix).
-define(NOMES, supernova_fenix_nomes).
-define(QUEDAS, supernova_fenix_quedas).
-define(AO_CAIR, {?MODULE, ao_cair}).
-define(GUARDADAS, 20).
-define(MOTIVO_MAX, 300).
%% How much of a reason is formatted before the credentials are taken out.
-define(MOTIVO_LIDO, 4000).

%% Install the handler. `AoCair` is called with each fall of a child of the
%% tree, in the process of the supervisor that reports it: it must be quick
%% and is never allowed to bring the supervisor down.
instalar(AoCair) ->
    tabelas(),
    persistent_term:put(?AO_CAIR, AoCair),
    case lists:member(?HANDLER, logger:get_handler_ids()) of
        true -> ok;
        false ->
            _ = logger:add_handler(?HANDLER, ?MODULE, #{level => error})
    end,
    nil.

%% Write down the supervisors of a started tree. `Nomes` is
%% `{nomes, Nome, Filhos}`, with the children in the order they were added:
%% gleam's static supervisor numbers them from zero in that order.
registrar(Pid, {nomes, Nome, Filhos}) ->
    tabelas(),
    ets:insert(?NOMES, {Pid, Nome, [N || {nomes, N, _} <- Filhos]}),
    Vivos = maps:from_list([{Id, Child}
                            || {Id, Child, _, _} <- supervisor:which_children(Pid),
                               is_pid(Child)]),
    lists:foldl(fun({nomes, _, Netos} = Filho, Id) ->
                    case {Netos, maps:find(Id, Vivos)} of
                        {[], _} -> ok;
                        {_, {ok, Child}} -> registrar(Child, Filho);
                        {_, error} -> ok
                    end,
                    Id + 1
                end, 0, Filhos),
    nil.

%% The falls kept, oldest first.
quedas() ->
    tabelas(),
    [Queda || {_, Queda} <- ets:tab2list(?QUEDAS)].

limpar() ->
    tabelas(),
    ets:delete_all_objects(?QUEDAS),
    ets:delete_all_objects(?NOMES),
    nil.

%% An exit reason as text that may be kept and sent: one line, with anything
%% that looks like a credential taken out, then cut short.
motivo(Reason) ->
    %% Credentials leave before the cut: a token cut in the middle is too
    %% short to be recognized, and its piece would stay.
    Texto = unicode:characters_to_binary(
              io_lib:format("~0tp", [Reason], [{chars_limit, ?MOTIVO_LIDO}])),
    cortar(sem_segredos(Texto)).

cortar(Texto) ->
    case string:length(Texto) > ?MOTIVO_MAX of
        true ->
            Inicio = unicode:characters_to_binary(
                       string:slice(Texto, 0, ?MOTIVO_MAX)),
            <<Inicio/binary, "...">>;
        false -> Texto
    end.

%% Stop a tree in order (SIGTERM, RFC section 4a). The caller is unlinked
%% first: it asked for the stop and must not receive the exit.
parar(Pid) ->
    unlink(Pid),
    Ref = monitor(process, Pid),
    exit(Pid, shutdown),
    receive
        {'DOWN', Ref, process, _, _} -> ok
    after 15000 ->
        exit(Pid, kill),
        receive {'DOWN', Ref, process, _, _} -> ok after 1000 -> ok end
    end,
    receive {'EXIT', Pid, _} -> ok after 0 -> ok end,
    nil.

%% logger callback. It runs in the process that logged: a supervisor.
log(#{msg := {report, #{label := {supervisor, Contexto}, report := Report}}},
    _Config) ->
    try guardar(Contexto, Report)
    catch _:_ -> ok
    end;
log(_Event, _Config) ->
    ok.

guardar(Contexto, Report) ->
    Sup = case proplists:get_value(supervisor, Report) of
              {Pid, _Mod} when is_pid(Pid) -> Pid;
              Pid when is_pid(Pid) -> Pid;
              _ -> undefined
          end,
    case ets:whereis(?NOMES) =/= undefined andalso ets:lookup(?NOMES, Sup) of
        [{_, NomeSup, NomesFilhos}] ->
            Offender = case proplists:get_value(offender, Report, []) of
                           L when is_list(L) -> L;
                           _ -> []
                       end,
            Filho = nome_do_filho(proplists:get_value(id, Offender), NomesFilhos),
            Queda = {queda,
                     erlang:system_time(millisecond),
                     NomeSup,
                     Filho,
                     atom_to_binary(Contexto, utf8),
                     motivo(proplists:get_value(reason, Report))},
            ets:insert(?QUEDAS, {erlang:unique_integer([monotonic]), Queda}),
            podar(),
            case Contexto of
                child_terminated ->
                    AoCair = persistent_term:get(?AO_CAIR, fun(_) -> nil end),
                    AoCair(Queda);
                _ -> ok
            end;
        _ -> ok
    end.

nome_do_filho(Id, Nomes) when is_integer(Id), Id >= 0, Id < length(Nomes) ->
    lists:nth(Id + 1, Nomes);
nome_do_filho(_, _) ->
    <<"desconhecido">>.

podar() ->
    case ets:info(?QUEDAS, size) of
        N when is_integer(N), N > ?GUARDADAS ->
            ets:delete(?QUEDAS, ets:first(?QUEDAS)),
            podar();
        _ -> ok
    end.

sem_segredos(Texto) ->
    Passos = [
        %% Telegram bot token, in a URL or alone.
        {<<"[0-9]{6,}:[A-Za-z0-9_-]{20,}">>, <<"[omitido]">>},
        %% name=value and name: value pairs with a telling name.
        %% The separators include what Erlang prints around a binary and in
        %% a map: `{token,<<"abc">>}`, `#{api_key => <<"sk-...">>}`.
        {<<"(token|secret|password|senha|api[_-]?key|authorization|bearer)"
           "([\"'=:\\s<>,]+)[^\\s\"',}\\]<>]+">>, <<"\\1\\2[omitido]">>},
        %% The query string of any URL.
        {<<"(https?://[^\\s\"'?]+)\\?[^\\s\"',}\\]>]+">>, <<"\\1?[omitido]">>}
    ],
    lists:foldl(fun({Padrao, Troca}, Acc) ->
                    re:replace(Acc, Padrao, Troca,
                               [global, caseless, unicode, {return, binary}])
                end, Texto, Passos).

%% The tables outlive whoever asks for them first: a process of their own
%% holds them, as in supernova_table_ffi.
tabelas() ->
    case ets:whereis(?QUEDAS) =/= undefined andalso
         ets:whereis(?NOMES) =/= undefined of
        true -> ok;
        false ->
            Parent = self(),
            Ref = make_ref(),
            spawn(fun() ->
                Criou = try
                    ets:new(?NOMES, [named_table, public, set]),
                    ets:new(?QUEDAS, [named_table, public, ordered_set]),
                    true
                catch error:badarg -> false
                end,
                Parent ! {Ref, done},
                case Criou of
                    true -> receive stop -> ok end;
                    false -> ok
                end
            end),
            receive {Ref, done} -> ok after 5000 -> ok end
    end.
