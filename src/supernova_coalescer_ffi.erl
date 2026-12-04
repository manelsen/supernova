-module(supernova_coalescer_ffi).
-export([add/6, flush_now/1]).

%% PRD-R: holds each chat's burst of messages and releases it as one turn.
%%
%% A single manager process (registered as `supernova_coalescer`) owns the
%% table, like the chat lanes. Each key holds the person who is writing, the
%% parts (newest first), when the first part arrived, the token of the live
%% timer and the function that releases the burst. A new part restarts the
%% timer: the token of the old one no longer matches, so it does nothing.
%%
%% Both calls answer only after the manager handled them, so a release
%% caused by a call (another person writing, `flush_now`) has already
%% happened when the call returns, and the caller's next message enters its
%% lane after the burst.

-define(NAME, supernova_coalescer).

add(Key, User, Message, WaitMs, MaxMs, Flush) ->
    call({add, Key, User, Message, WaitMs, MaxMs, Flush}).

flush_now(Key) ->
    call({flush_now, Key}).

call(Request) ->
    Ref = make_ref(),
    manager() ! {Request, self(), Ref},
    receive
        {Ref, ok} -> nil
    after 5000 -> nil
    end.

manager() ->
    case whereis(?NAME) of
        undefined ->
            Pid = spawn(fun() -> loop(#{}) end),
            try register(?NAME, Pid) of
                true -> Pid
            catch
                error:badarg ->
                    exit(Pid, kill),
                    manager()
            end;
        Pid ->
            Pid
    end.

loop(Bursts) ->
    receive
        {{add, Key, User, Message, WaitMs, MaxMs, Flush}, From, Ref} ->
            Now = erlang:monotonic_time(millisecond),
            Bursts1 =
                case maps:find(Key, Bursts) of
                    {ok, {User, Parts, First, _OldToken, _OldFlush}} ->
                        schedule(Key, User, [Message | Parts], First, Now,
                                 WaitMs, MaxMs, Flush, Bursts);
                    {ok, Other} ->
                        release(Key, Other),
                        schedule(Key, User, [Message], Now, Now,
                                 WaitMs, MaxMs, Flush, Bursts);
                    error ->
                        schedule(Key, User, [Message], Now, Now,
                                 WaitMs, MaxMs, Flush, Bursts)
                end,
            From ! {Ref, ok},
            loop(Bursts1);
        {{flush_now, Key}, From, Ref} ->
            Bursts1 = take(Key, Bursts),
            From ! {Ref, ok},
            loop(Bursts1);
        {expire, Key, Token} ->
            case maps:find(Key, Bursts) of
                {ok, {_, _, _, Token, _}} -> loop(take(Key, Bursts));
                _ -> loop(Bursts)
            end;
        _ ->
            loop(Bursts)
    end.

%% Wait `WaitMs` for the next part, but never past `MaxMs` from the first.
schedule(Key, User, Parts, First, Now, WaitMs, MaxMs, Flush, Bursts) ->
    Left = max(0, First + MaxMs - Now),
    Token = make_ref(),
    erlang:send_after(min(WaitMs, Left), self(), {expire, Key, Token}),
    Bursts#{Key => {User, Parts, First, Token, Flush}}.

take(Key, Bursts) ->
    case maps:take(Key, Bursts) of
        {Burst, Rest} ->
            release(Key, Burst),
            Rest;
        error ->
            Bursts
    end.

%% A release that fails must not take the other chats' bursts with it.
release(Key, {_User, Parts, _First, _Token, Flush}) ->
    try
        Flush(lists:reverse(Parts))
    catch
        Class:Reason ->
            io:format(standard_error,
                      "error: burst release failed key=~ts ~p:~p~n",
                      [Key, Class, Reason])
    end.
