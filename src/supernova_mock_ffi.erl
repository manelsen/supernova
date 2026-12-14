-module(supernova_mock_ffi).
-export([ensure_hackney/0, clear_prompts/0, record_prompt/1, prompts/0, sim_http/5, network_fail_once/1, clock_set/1, clock_now/0, clear_candidates/0, candidate_index/1]).

-define(max_prompts, 200).

%% Return true exactly once per key in the calling process. Used by the mock
%% provider to simulate a network failure followed by a successful retry.
clock_set(Timestamp) ->
    persistent_term:put({supernova_mock_clock}, Timestamp).

clock_now() ->
    persistent_term:get({supernova_mock_clock}, 0).

network_fail_once(Key) ->
    case get({mock_network_fail_once, Key}) of
        undefined ->
            put({mock_network_fail_once, Key}, true),
            true;
        _ -> false
    end.

ensure_hackney() -> application:ensure_all_started(hackney).

sim_http(Method, Port, Path, Token, Body) ->
    Url = lists:concat(["http://127.0.0.1:", Port, binary_to_list(Path)]),
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)},
               {"content-type", "application/json"}],
    Request = {Url, Headers, "application/json", Body},
    _ = application:ensure_all_started(inets),
    case httpc:request(binary_to_atom(Method, utf8), Request, [{timeout, 5000}], [{body_format, binary}]) of
        {ok, {{_, Status, _}, _, ResponseBody}} -> {Status, ResponseBody};
        {error, _} -> {0, <<>>}
    end.

clear_prompts() ->
    persistent_term:put({supernova, mock_prompts}, []).

record_prompt(Prompt) ->
    Existing = persistent_term:get({supernova, mock_prompts}, []),
    Updated = lists:sublist([Prompt | Existing], ?max_prompts),
    persistent_term:put({supernova, mock_prompts}, Updated),
    ok.

prompts() ->
    persistent_term:get({supernova, mock_prompts}, []).

%% The Best-of-3 tests ask the three generations of one turn for an index:
%% each gets a different number, atomically, so the mock writes three
%% distinct candidates from the same prompt. The key is the turn's, taken from
%% the marker in the message, so two turns never share a counter and a test
%% never depends on the order the turns ran in.
-define(candidates_table, supernova_mock_candidates).

clear_candidates() ->
    ensure_candidates_table(),
    ets:delete_all_objects(?candidates_table),
    ok.

candidate_index(Key) ->
    ensure_candidates_table(),
    ets:update_counter(?candidates_table, Key, {2, 1}, {Key, 0}).

%% Two parallel generations can both find no table; the loser of the race gets
%% badarg instead of a crash, and both go on to the same counter.
ensure_candidates_table() ->
    case ets:info(?candidates_table, size) of
        undefined ->
            try ets:new(?candidates_table, [named_table, public, set, {write_concurrency, true}]) of
                Table ->
                    catch ets:give_away(Table, whereis(init), []),
                    ok
            catch
                error:badarg -> ok
            end;
        _ -> ok
    end.
