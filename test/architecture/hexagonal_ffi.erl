-module(hexagonal_ffi).
-export([external_targets/1]).

%% Every Erlang target named by an `@external(erlang, "m", "f")` in a Gleam
%% source, as `<<"m:f">>`, without repeats.
external_targets(Source) ->
  case re:run(Source, <<"@external\\(\\s*erlang,\\s*\"([^\"]*)\",\\s*\"([^\"]*)\"">>,
              [global, {capture, all_but_first, binary}]) of
    {match, Found} -> lists:usort([<<M/binary, ":", F/binary>> || [M, F] <- Found]);
    nomatch -> []
  end.
