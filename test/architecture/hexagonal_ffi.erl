-module(hexagonal_ffi).
-export([external_targets/1, imports/1, impure/2]).

%% Source-level analysis for the hexagonal architecture checks (PRD
%% Hexagonal, E1; RFC, section 4). It works on text with regular
%% expressions, not on the compiler's view of the code, so it approximates:
%% see the RFC for what it does not see.

-define(NAME, "[a-z_][a-z0-9_]*").

%% Library modules whose functions are effects, and which of them. The
%% import says which library a name is: an alias or an unqualified import
%% is the same module, and a local name that only looks like one is not.
effects() ->
  #{<<"gleam/erlang/process">> =>
      %% Building a selector or naming a subject touches nothing.
      <<"^(?!(?:new_selector|map_selector|merge_selector|select|select_map|select_record"
        "|select_other|select_trapped_exits|select_specific_monitor|select_monitors"
        "|deselect|deselect_specific_monitor|named_subject|subject_name"
        "|unsafely_create_subject)$)\\w+$">>,
    <<"gleam/otp/actor">> => <<"^(call|start|send|new\\w*)$">>,
    <<"gleam/otp/supervisor">> => <<"^\\w+$">>,
    <<"gleam/otp/static_supervisor">> => <<"^\\w+$">>,
    <<"gleam/erlang/reference">> => <<"^new$">>,
    <<"gleam/time/timestamp">> => <<"^system_time$">>,
    <<"gleam/crypto">> => <<"^strong_random\\w*$">>,
    <<"gleam/io">> => <<"^\\w+$">>,
    <<"gleam/httpc">> => <<"^\\w+$">>,
    <<"gleam/hackney">> => <<"^\\w+$">>,
    <<"simplifile">> => <<"^\\w+$">>,
    <<"envoy">> => <<"^\\w+$">>,
    <<"logging">> => <<"^\\w+$">>,
    <<"stratus">> => <<"^\\w+$">>,
    <<"mist">> => <<"^\\w+$">>,
    <<"yay">> => <<"^parse_file$">>}.

effect(Target, Function) ->
  case maps:find(Target, effects()) of
    {ok, Re} -> re:run(Function, Re) =/= nomatch;
    error -> false
  end.

%% Every Erlang target named by an `@external(erlang, "m", "f")` in a Gleam
%% source, as `<<"m:f">>`, without repeats.
external_targets(Source) ->
  lists:usort([<<M/binary, ":", F/binary>> || [M, F] <- all(Source, external_re())]).

%% The modules a source imports, without repeats.
imports(Source) ->
  lists:usort([Target || {Target, _, _} <- import_list(clean(Source))]).

%% The impure functions of a set of modules, as `{Module, Function, Why}`.
%% `Why` is the effect itself or the next function on the way to it.
impure(Modules, PureTargets) ->
  Pure = sets:from_list(PureTargets),
  Parsed = [{Name, parse(Source)} || {Name, Source} <- Modules],
  Known = sets:from_list([Name || {Name, _} <- Parsed]),
  Facts = lists:append([facts(Name, Module, Known, Pure) || {Name, Module} <- Parsed]),
  Start = maps:from_list([{Key, Why} || {Key, {impure, Why}, _} <- Facts]),
  Final = spread([{Key, Deps} || {Key, pure, Deps} <- Facts], Start),
  lists:sort([{Module, Function, Why} || {{Module, Function}, Why} <- maps:to_list(Final)]).

%% ---------------------------------------------------------------------------
%% Parsing
%% ---------------------------------------------------------------------------

external_re() ->
  <<"@external\\(\\s*erlang,\\s*\"([^\"]*)\",\\s*\"([^\"]*)\"\\s*,?\\s*\\)">>.

%% Comments and string contents say nothing about what the code does, and a
%% string may hold text that looks like code.
clean(Source) ->
  Marked = replace(Source, external_re(), <<"@ext \\1:\\2">>),
  NoCommentLines = replace(Marked, <<"^[ \\t]*//[^\\n]*$">>, <<>>, [multiline]),
  NoStrings = replace(NoCommentLines, <<"\"(?:[^\"\\\\]|\\\\.)*\"">>, <<"\"\"">>, [dotall]),
  replace(NoStrings, <<"//[^\\n]*$">>, <<>>, [multiline]).

parse(Source) ->
  Clean = clean(Source),
  Imports = import_list(Clean),
  Aliases = maps:from_list([{Alias, Target} || {Target, Alias, _} <- Imports]),
  Unqualified = maps:from_list(lists:append([Items || {_, _, Items} <- Imports])),
  #{aliases => Aliases, unqualified => Unqualified,
    functions => functions(binary:split(Clean, <<"\n">>, [global]))}.

%% `{Target, Alias, [{LocalName, {Target, Name}}]}` for each import.
import_list(Clean) ->
  Re = <<"^import ([a-z0-9_/]+)(?:\\.\\{([^}]*)\\})?(?: as (" ?NAME "))?">>,
  [begin
     [Target | Rest] = Match,
     Items = case Rest of [I | _] -> I; [] -> <<>> end,
     Alias = case Rest of
               [_, A] when A =/= <<>> -> A;
               _ -> lists:last(binary:split(Target, <<"/">>, [global]))
             end,
     {Target, Alias, unqualified(Target, Items)}
   end || Match <- all(Clean, Re, [multiline])].

unqualified(Target, Items) ->
  lists:filtermap(
    fun(Raw) ->
      Item = string:trim(Raw),
      case re:run(Item, <<"^(" ?NAME ")(?:\\s+as\\s+(" ?NAME "))?$">>, [{capture, all_but_first, binary}]) of
        {match, [<<"type">> | _]} -> false;
        {match, [Name]} -> {true, {Name, {Target, Name}}};
        {match, [Name, Local]} -> {true, {Local, {Target, Name}}};
        nomatch -> false
      end
    end,
    binary:split(Items, <<",">>, [global])).

%% `[{Name, ExternalTargetOrNone, BodyLines}]`: the top-level functions.
functions(Lines) ->
  functions(Lines, none, none, []).

functions([], _Pending, Current, Done) ->
  lists:reverse(close(Current, Done));
functions([Line | Rest], Pending, Current, Done) ->
  case Line of
    <<"@ext ", Target/binary>> ->
      functions(Rest, string:trim(Target), none, close(Current, Done));
    _ ->
      case re:run(Line, <<"^(?:pub )?fn (" ?NAME ")\\(">>, [{capture, all_but_first, binary}]) of
        {match, [Name]} ->
          functions(Rest, none, {Name, Pending, [Line]}, close(Current, Done));
        nomatch ->
          case {top_level(Line), Current} of
            {true, _} -> functions(Rest, Pending, none, close(Current, Done));
            {false, none} -> functions(Rest, Pending, none, Done);
            {false, {Name, Ext, Body}} -> functions(Rest, Pending, {Name, Ext, [Line | Body]}, Done)
          end
      end
  end.

close(none, Done) -> Done;
close({Name, Ext, Body}, Done) -> [{Name, Ext, lists:reverse(Body)} | Done].

%% A line that starts something else at column 0. A closing brace or
%% parenthesis still belongs to the function above it.
top_level(<<>>) -> false;
top_level(<<C, _/binary>>) -> not lists:member(C, " \t})").

%% ---------------------------------------------------------------------------
%% Facts per function
%% ---------------------------------------------------------------------------

facts(Module, #{aliases := Aliases, unqualified := Unqualified, functions := Functions}, Known, Pure) ->
  Own = sets:from_list([Name || {Name, _, _} <- Functions]),
  [fact(Module, Function, Aliases, Unqualified, Own, Known, Pure) || Function <- Functions].

fact(Module, {Name, Ext, _Body}, _Aliases, _Unqualified, _Own, _Known, Pure) when Ext =/= none ->
  case sets:is_element(Ext, Pure) of
    true -> {{Module, Name}, pure, []};
    false -> {{Module, Name}, {impure, <<"@external ", Ext/binary>>}, []}
  end;
fact(Module, {Name, none, Lines}, Aliases, Unqualified, Own, Known, _Pure) ->
  Text = iolist_to_binary(lists:join(<<"\n">>, Lines)),
  {Signature, Body} = case binary:split(Text, <<"{">>) of
                        [S, B] -> {S, B};
                        [S] -> {S, <<>>}
                      end,
  Bound = bound(Signature, Body),
  %% `alias.function`, where the alias is an import and not a local name.
  Qualified = [{maps:get(Alias, Aliases), Alias, Function}
               || [Alias, Function] <- all(Body, <<"(?<![.\\w])(" ?NAME ")\\.(" ?NAME ")\\b">>),
                  not sets:is_element(Alias, Bound),
                  maps:is_key(Alias, Aliases)],
  Plain = lists:usort([Token || [Token] <- all(Body, <<"(?<![.\\w])(" ?NAME ")\\b(?!\\s*:)">>),
                                not sets:is_element(Token, Bound)]),
  Imported = [{Token, maps:get(Token, Unqualified)} || Token <- Plain, maps:is_key(Token, Unqualified)],
  Effects = [<<Alias/binary, ".", Function/binary>> || {Target, Alias, Function} <- Qualified, effect(Target, Function)]
            ++ [Token || {Token, {Target, Function}} <- Imported, effect(Target, Function)],
  case Effects of
    [Effect | _] ->
      {{Module, Name}, {impure, Effect}, []};
    [] ->
      Local = [{Module, Token} || Token <- Plain, Token =/= Name, sets:is_element(Token, Own)],
      Deps = [{Target, Function} || {Target, _, Function} <- Qualified, sets:is_element(Target, Known)]
             ++ [Dep || {_, {Target, _} = Dep} <- Imported, sets:is_element(Target, Known)],
      {{Module, Name}, pure, lists:usort(Local ++ Deps)}
  end.

%% The names a function binds: its parameters, and what `let`, `use`, an
%% anonymous function or a `case` pattern introduce. A name before a dot is
%% a module qualifier or a record, never a binding.
bound(Signature, Body) ->
  [_ | Params] = names(Signature),
  Lets = [P || [P] <- all(Body, <<"\\blet\\s+(?:assert\\s+)?([^=\\n]*)=">>)],
  Uses = [P || [P] <- all(Body, <<"\\buse\\s+([^<\\n]*)<-">>)],
  Lambdas = [P || [P] <- all(Body, <<"\\bfn\\s*\\(([^)]*)\\)">>)],
  %% A guard is an expression: only what comes before `if` binds.
  Patterns = [Pattern
              || [Clause] <- all(Body, <<"^[ \\t]*([^\\n]*?)[ \\t]*->">>, [multiline]),
                 Pattern <- [hd(binary:split(Clause, <<" if ">>))],
                 re:run(Pattern, <<"\\bfn\\b|<-|=">>) =:= nomatch],
  sets:from_list(Params ++ lists:append([names(P) || P <- Lets ++ Uses ++ Lambdas ++ Patterns])).

names(Text) ->
  [Name || [Name] <- all(Text, <<"(?<![.\\w])(" ?NAME ")\\b(?!\\s*\\.)">>)].

%% ---------------------------------------------------------------------------
%% Propagation
%% ---------------------------------------------------------------------------

spread(Pending, Impure) ->
  {Now, Later} = lists:partition(
                   fun({_, Deps}) -> lists:any(fun(Dep) -> maps:is_key(Dep, Impure) end, Deps) end,
                   Pending),
  case Now of
    [] -> Impure;
    _ ->
      Found = [{Key, why(hd([Dep || Dep <- Deps, maps:is_key(Dep, Impure)]))} || {Key, Deps} <- Now],
      spread(Later, maps:merge(Impure, maps:from_list(Found)))
  end.

why({Module, Function}) ->
  <<"chama ", Module/binary, ".", Function/binary>>.

%% ---------------------------------------------------------------------------
%% Regular expression helpers
%% ---------------------------------------------------------------------------

all(Text, Re) -> all(Text, Re, []).

all(Text, Re, Options) ->
  case re:run(Text, Re, [global, unicode, {capture, all_but_first, binary} | Options]) of
    {match, Found} -> Found;
    nomatch -> []
  end.

replace(Text, Re, With) -> replace(Text, Re, With, []).

replace(Text, Re, With, Options) ->
  re:replace(Text, Re, With, [global, unicode, {return, binary} | Options]).
