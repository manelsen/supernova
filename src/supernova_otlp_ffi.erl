%% OTLP/HTTP transport: one POST of a JSON body, for the span exporter.
-module(supernova_otlp_ffi).

-export([post_json/2, ensure_transports/0, running_transports/0, stop_tls/0]).

-define(TIMEOUT_MS, 5000).

%% The OTP applications httpc posts through: inets for any URL, ssl for https.
%% A hosted collector is https, so starting only inets turns every export into
%% a failure line.
ensure_transports() ->
    _ = application:ensure_all_started(inets),
    _ = application:ensure_all_started(ssl),
    ok.

%% The ones that are up, in the order they are needed.
running_transports() ->
    [atom_to_binary(App, utf8)
     || App <- [inets, ssl],
        lists:keymember(App, 1, application:which_applications())].

%% Puts the node back in the state a fresh container is in, where nothing has
%% started ssl yet: the transport test needs that state to prove the transport
%% brings ssl up itself. Production never stops it.
stop_tls() ->
    _ = application:stop(ssl),
    ok.

post_json(UrlBin, BodyBin) ->
    ok = ensure_transports(),
    Url = unicode:characters_to_list(UrlBin),
    Body = unicode:characters_to_binary(BodyBin),
    Request = {Url, [], "application/json", Body},
    Options = [{timeout, ?TIMEOUT_MS}, {connect_timeout, ?TIMEOUT_MS}
               | tls_options(Url)],
    case httpc:request(post, Request, Options, [{body_format, binary}]) of
        {ok, {{_Version, Status, _Reason}, _Headers, _Reply}} ->
            {ok, Status};
        {error, Reason} ->
            {error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}
    end.

%% httpc verifies nothing by default. An https collector is verified against
%% the machine's CA certificates when it has any; a container without them can
%% still post, unverified, rather than losing every span.
tls_options(Url) ->
    case uri_string:parse(Url) of
        #{scheme := "https", host := Host} -> [{ssl, ssl_options(Host)}];
        _ -> []
    end.

ssl_options(Host) ->
    Sni = [{server_name_indication, Host}],
    try public_key:cacerts_get() of
        [] -> Sni;
        Cacerts ->
            [{verify, verify_peer}, {cacerts, Cacerts}, {depth, 3} | Sni]
    catch
        _:_ -> Sni
    end.
