-module(supernova_codigo_ffi).
-export([random_code/0, sha256_hex/1]).

%% PRD-W, W-06: access codes. Eight characters with no 0/O or 1/I (40
%% bits), shown as SN-XXXX-XXXX.
random_code() ->
    Alphabet = <<"ABCDEFGHJKLMNPQRSTUVWXYZ23456789">>,
    << <<(binary:at(Alphabet, B rem 32))>> || <<B>> <= crypto:strong_rand_bytes(8) >>.

sha256_hex(Value) ->
    list_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= crypto:hash(sha256, Value)]).
