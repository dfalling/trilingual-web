-module(trilingual_web_ffi).

-export([now_ms/0, format_utc/1]).

%% Milliseconds since the Unix epoch.
now_ms() ->
    erlang:system_time(millisecond).

%% Formats epoch milliseconds as e.g. "2026-12-28T20:15:04Z".
format_utc(Ms) ->
    unicode:characters_to_binary(
      calendar:system_time_to_rfc3339(Ms, [{unit, millisecond}, {offset, "Z"}])).
