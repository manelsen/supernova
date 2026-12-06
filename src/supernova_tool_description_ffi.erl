-module(supernova_tool_description_ffi).
-export([ordered_fields/1]).

%% Preserve the provider's JSON field order for the generic preview.
ordered_fields(Json) ->
    Finish = fun(Fields, Acc) -> {{object, lists:reverse(Fields)}, Acc} end,
    try json:decode(Json, nil, #{object_finish => Finish}) of
        {{object, Fields}, nil, <<>>} -> {ok, Fields};
        _ -> {error, nil}
    catch
        error:_ -> {error, nil}
    end.
