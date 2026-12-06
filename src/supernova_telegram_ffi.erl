-module(supernova_telegram_ffi).

-export([send/6, send_status/6, request_options/2]).

send(Method, Url, Headers, Body, RecvTimeoutMs, ConnectTimeoutMs) ->
    send(Method, Url, Headers, Body, RecvTimeoutMs, ConnectTimeoutMs, supernova_telegram_poll).

send_status(Method, Url, Headers, Body, RecvTimeoutMs, ConnectTimeoutMs) ->
    send(Method, Url, Headers, Body, RecvTimeoutMs, ConnectTimeoutMs, false).

send(Method, Url, Headers, Body, RecvTimeoutMs, ConnectTimeoutMs, Pool) ->
    NormalizedMethod =
        case Method of
            <<"GET">> -> get;
            <<"POST">> -> post;
            <<"PUT">> -> put;
            <<"PATCH">> -> patch;
            <<"DELETE">> -> delete;
            "GET" -> get;
            "POST" -> post;
            "PUT" -> put;
            "PATCH" -> patch;
            "DELETE" -> delete;
            _ -> get
        end,
    Options = request_options(RecvTimeoutMs, ConnectTimeoutMs, Pool),
    case hackney:request(NormalizedMethod, Url, Headers, Body, Options) of
        {ok, Status, ResponseHeaders, ResponseBody} ->
            {ok, {response, Status, ResponseHeaders, ResponseBody}};
        {ok, Status, ResponseHeaders} ->
            {ok, {response, Status, ResponseHeaders, <<>>}};
        {error, Error} ->
            {error, normalize_error(Error)}
    end.

normalize_error(timeout) ->
    <<"timeout">>;
normalize_error({closed, timeout}) ->
    <<"timeout">>;
normalize_error(Reason) ->
    unicode:characters_to_binary(io_lib:format("~p", [Reason])).

%% Every timeout explicit: hackney 4 reads none of them from the application
%% environment, and leaves `recv_timeout` at infinity. The pool is the poll's
%% own, because hackney keeps a request's `recv_timeout` on the pooled
%% connection, where it would reach every later call that reuses it.
request_options(RecvTimeoutMs, ConnectTimeoutMs) ->
    request_options(RecvTimeoutMs, ConnectTimeoutMs, supernova_telegram_poll).

request_options(RecvTimeoutMs, ConnectTimeoutMs, Pool) ->
    [{with_body, true},
     {pool, Pool},
     {recv_timeout, RecvTimeoutMs},
     {connect_timeout, ConnectTimeoutMs},
     {checkout_timeout, ConnectTimeoutMs}].
