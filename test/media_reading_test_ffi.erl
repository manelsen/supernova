-module(media_reading_test_ffi).
-export([count_preference_loads/1]).

count_preference_loads(Run) ->
    MFA = {'supernova@core@preferences', load, 2},
    {module, _} = code:ensure_loaded(element(1, MFA)),
    Session = trace:session_create(media_reading_test, self(), []),
    try
        1 = trace:function(Session, MFA, true, [call_count]),
        Run(),
        {call_count, Count} = trace:info(Session, MFA, call_count),
        Count
    after
        trace:session_destroy(Session)
    end.
