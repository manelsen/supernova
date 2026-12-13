%% OTLP/HTTP transport: one POST of a JSON body, for the span exporter.
-module(supernova_otlp_ffi).

-export([post_json/2]).

-define(TIMEOUT_MS, 5000).

post_json(UrlBin, BodyBin) ->
    _ = application:ensure_all_started(inets),
    Url = unicode:characters_to_list(UrlBin),
    Body = unicode:characters_to_binary(BodyBin),
    Request = {Url, [], "application/json", Body},
    Options = [{timeout, ?TIMEOUT_MS}, {connect_timeout, ?TIMEOUT_MS}],
    case httpc:request(post, Request, Options, [{body_format, binary}]) of
        {ok, {{_Version, Status, _Reason}, _Headers, _Reply}} ->
            {ok, Status};
        {error, Reason} ->
            {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.
