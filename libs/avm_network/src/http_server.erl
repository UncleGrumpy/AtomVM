%
% This file is part of AtomVM.
%
% Copyright 2019-2022 Davide Bettio <davide@uninstall.it>
%
% Licensed under the Apache License, Version 2.0 (the "License");
% you may not use this file except in compliance with the License.
% You may obtain a copy of the License at
%
%    http://www.apache.org/licenses/LICENSE-2.0
%
% Unless required by applicable law or agreed to in writing, software
% distributed under the License is distributed on an "AS IS" BASIS,
% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
% See the License for the specific language governing permissions and
% limitations under the License.
%
% SPDX-License-Identifier: Apache-2.0 OR LGPL-2.1-or-later
%

%%-----------------------------------------------------------------------------
%% @doc A partial HTTP/1.1 server implementation for AtomVM.
%%
%% start_server/2 serves plain HTTP over gen_tcp: connections are received
%% in active mode, as {tcp, Socket, Packet} messages, and each parsed request
%% is routed to a handler module through the Router.
%%
%% start_server/3 accepts listen options forwarded to gen_tcp:listen/2 (such
%% as {nodelay, true}, {reuseaddr, true}, or {inet_backend, socket}), or
%% {ssl, [ssl:tls_server_option()]} to serve HTTPS.  HTTPS connections are
%% terminated with the ssl module (ssl:listen/2, ssl:transport_accept/1,2
%% and ssl:handshake/1,2,3) and served from a passive read loop.
%%
%% <em><b>Note.</b> TLS connections are always read passively with
%% ssl:recv/2: the AtomVM ssl module has no active mode and never delivers
%% {ssl, ...} messages (see the ssl module documentation).</em>
%% @end
%%-----------------------------------------------------------------------------
-module(http_server).

-export([start_server/2, start_server/3, stop/1, reply/3, reply/4, parse_query_string/1]).

-define(HANDSHAKE_TIMEOUT, 5000).

start_server(Port, Router) ->
    start_server(Port, Router, []).

%% @doc Start an HTTP or HTTPS server on the given port.
%%
%% For plain HTTP, Options are forwarded to gen_tcp:listen/2 (for example
%% [{nodelay, true}, {reuseaddr, true}] or [{inet_backend, socket}]).  Because
%% plain HTTP requests are served in active mode with list packets, `list` is
%% always added and options selecting binary mode (`binary`, `{binary, true}`,
%% `{mode, binary}`, `{list, false}`) or non-active mode (`{active, false}`,
%% `{active, once}`, ...) are rejected with `{error, {unsupported, Invalid}}`.
%%
%% When Options includes `{ssl, SSLServerOptions}` (where SSLServerOptions is a
%% list of ssl server options, e.g. `[{certfile, "myapp/priv/certs/server.pem"},
%% {keyfile, "myapp/priv/certs/server_key.pem"}, {verify, verify_none}]`),
%% serves HTTPS via ssl:listen/2.  Additional top-level options (such as
%% `{reuseaddr, Boolean}`) are forwarded to ssl:listen/2 ahead of
%% SSLServerOptions.
%%
%% Returns `{ok, Server, Pid}` on success: Server is an opaque handle to pass
%% to stop/1 to shut the server down cleanly; Pid is the initial accept
%% process.  Returns `{error, Reason}` on failure.
start_server(Port, Router, Options) ->
    case parse_options(Options) of
        {ok, {gen_tcp, Config}} ->
            case gen_tcp:listen(Port, Config) of
                {ok, ListenSocket} ->
                    {ok, ListenSocket, spawn(fun() -> accept(ListenSocket, Router) end)};
                Error ->
                    erlang:display(Error),
                    Error
            end;
        {ok, {ssl, SSLOptions}} ->
            case ssl:listen(Port, SSLOptions) of
                {ok, ListenSocket} ->
                    {ok, {ssl, ListenSocket}, spawn(fun() -> accept_ssl(ListenSocket, Router) end)};
                Error ->
                    erlang:display(Error),
                    Error
            end;
        OptError ->
            OptError
    end.

%% @private
parse_options(Options) when is_list(Options) ->
    case extract_ssl_options(Options, undefined, []) of
        {ok, undefined, TcpOptions} ->
            parse_tcp_options(TcpOptions, {inet_backend, inet}, [list], []);
        {ok, SSLServerOptions, TopLevelOptions} ->
            parse_ssl_options(TopLevelOptions ++ SSLServerOptions);
        {error, _} = Error ->
            Error
    end;
parse_options(Options) ->
    {error, {unsupported, Options}}.

%% @private
extract_ssl_options([], SSLOptions, OtherOptions) ->
    {ok, SSLOptions, lists:reverse(OtherOptions)};
extract_ssl_options([{ssl, SSLOptions} | Tail], undefined, OtherOptions) when
    is_list(SSLOptions)
->
    extract_ssl_options(Tail, SSLOptions, OtherOptions);
extract_ssl_options([{ssl, _} = Opt | _Tail], _SSLOptions, _OtherOptions) ->
    {error, {unsupported, [Opt]}};
extract_ssl_options([Option | Tail], SSLOptions, OtherOptions) ->
    extract_ssl_options(Tail, SSLOptions, [Option | OtherOptions]).

%% @private
%% Plain HTTP requests are served in active mode with list packets (see loop/1
%% and parse_http/2), so `list` is always added to the options passed to
%% gen_tcp:listen/2 (the socket backend defaults to binary delivery), and
%% options selecting valid but unsupported gen_tcp options are rejected,
%% including binary mode (`binary`, `{binary, true}`, `{mode, binary}`,
%% `{list, false}`) or passive mode (any `{active, _}` other than
%% `{active, true}`, e.g. `{active, false}` or `{active, once}`).
parse_tcp_options([], Backend, Options, []) ->
    {ok, {gen_tcp, [Backend | lists:reverse(Options)]}};
parse_tcp_options([], _Backend, _Options, Invalid) ->
    {error, {unsupported, lists:reverse(Invalid)}};
parse_tcp_options([binary | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, [binary | Invalid]);
parse_tcp_options([{binary, true} = Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, [Option | Invalid]);
parse_tcp_options([{mode, binary} = Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, [Option | Invalid]);
parse_tcp_options([{list, false} = Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, [Option | Invalid]);
parse_tcp_options([{active, true} = Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, [Option | Options], Invalid);
parse_tcp_options([{active, _} = Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, [Option | Invalid]);
parse_tcp_options([{inet_backend, _} = Backend | Tail], _, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, Options, Invalid);
parse_tcp_options([Option | Tail], Backend, Options, Invalid) ->
    parse_tcp_options(Tail, Backend, [Option | Options], Invalid).

%% @private
%% TLS connections are always served passively with ssl:recv/2 (AtomVM's ssl
%% module has no active mode), so any {active, _} other than {active, false}
%% is rejected.  Other options are forwarded to ssl:listen/2 for validation.
parse_ssl_options(Options) ->
    case [Opt || Opt = {active, Active} <- Options, Active =/= false] of
        [] -> {ok, {ssl, Options}};
        Invalid -> {error, {unsupported, Invalid}}
    end.

%% @doc Stop an HTTP or HTTPS server started with start_server/2,3.
%%
%% Closes the listening socket, which causes the accept loop to return
%% {error, closed} and exit, releasing the server's resources (including the
%% TLS configuration held by an HTTPS listener).  Established connections
%% are not affected.
stop({ssl, ListenSocket}) ->
    ssl:close(ListenSocket);
stop(ListenSocket) ->
    gen_tcp:close(ListenSocket).

accept(ListenSocket, Router) ->
    try gen_tcp:accept(ListenSocket) of
        {ok, _Socket} ->
            spawn(fun() -> accept(ListenSocket, Router) end),
            loop(Router);
        {error, closed} ->
            % The listener was closed with stop/1: exit quietly.
            ok;
        {error, Error} ->
            gen_tcp:close(ListenSocket),
            erlang:display(Error),
            erlang:error(Error)
    catch
        exit:{normal, _} ->
            % gen_tcp_socket stops normally on close/1 while accept is pending.
            ok;
        exit:{noproc, _} ->
            ok
    end.

%% @private Accept loop for HTTPS connections: accept a TCP connection,
%% terminate TLS on it with ssl:transport_accept/1 and ssl:handshake/2, then
%% serve HTTP requests over it.
accept_ssl(ListenSocket, Router) ->
    case ssl:transport_accept(ListenSocket) of
        {ok, HsSocket} ->
            spawn(fun() -> accept_ssl(ListenSocket, Router) end),
            handshake_and_serve(HsSocket, Router);
        {error, closed} ->
            % The listener was closed with stop/1: exit quietly.
            ok;
        {error, Error} ->
            ssl:close(ListenSocket),
            erlang:display(Error),
            erlang:error(Error)
    end.

handshake_and_serve(HsSocket, Router) ->
    case ssl:handshake(HsSocket, ?HANDSHAKE_TIMEOUT) of
        {ok, SSLSocket} ->
            ssl_loop(SSLSocket, Router);
        {error, _Reason} = Error ->
            erlang:display(Error)
    end.

%% @private Serve HTTP requests over a TLS connection: TLS sockets are
%% passive, so data is read with ssl:recv/2 (the ssl module never delivers
%% {ssl, ...} messages).
ssl_loop(SSLSocket, Router) ->
    ssl_loop(SSLSocket, Router, {waiting_request_line, [], []}).

ssl_loop(SSLSocket, Router, OldStateAndData) ->
    case ssl:recv(SSLSocket, 0) of
        {ok, Data} ->
            % TLS data may be a binary (AtomVM, and OTP in binary mode) or
            % a list (OTP list mode); the parser works on character lists.
            DataList =
                case Data of
                    Bin when is_binary(Bin) -> binary_to_list(Bin);
                    List -> List
                end,
            case parse_http(DataList, OldStateAndData) of
                {got_request, RequestData} ->
                    Conn = [{socket, SSLSocket}, {transport, ssl} | RequestData],
                    dispatch_request(Conn, Router);
                {need_more, StateAndData} ->
                    ssl_loop(SSLSocket, Router, StateAndData)
            end;
        {error, _Reason} ->
            ok
    end.

loop(Router) ->
    loop(Router, {waiting_request_line, [], []}).

loop(Router, OldStateAndData) ->
    receive
        {tcp_closed, _Socket} ->
            ok;
        {tcp, Socket, Packet} ->
            case parse_http(Packet, OldStateAndData) of
                {got_request, RequestData} ->
                    Conn = [{socket, Socket}, {transport, gen_tcp} | RequestData],
                    dispatch_request(Conn, Router);
                {need_more, StateAndData} ->
                    loop(Router, StateAndData)
            end
    end.

%% @private Dispatch a fully parsed request to the Router handler.
dispatch_request(Conn, Router) ->
    Method = proplists:get_value(method, Conn),
    PathTokens = proplists:get_value(uri, Conn),
    case find_route(Method, PathTokens, Router) of
        {ok, Module} ->
            {ok, _UpdatedConn} = Module:handle_req(Method, split(PathTokens), Conn),
            ok;
        {error, 404} ->
            {ok, _ClosedConn} = reply(404, <<"Not Found">>, Conn),
            ok
    end.

find_route(_Method, _Path, []) ->
    {error, 404};
find_route(Method, Path, [{Target, Mod, _Opts} | T]) ->
    if
        Path == Target ->
            {ok, Mod};
        Target == "*" ->
            {ok, Mod};
        true ->
            find_route(Method, Path, T)
    end.

reply(StatusCode, ReplyBody, Conn) ->
    {ok, NewConn} = reply(
        StatusCode, ReplyBody, [<<"Content-Type: text/html\r\nConnection: close\r\n">>], Conn
    ),
    close(NewConn),
    ClosedConn =
        case proplists:get_value(closed, NewConn) of
            undefined -> [{closed, true} | NewConn];
            true -> NewConn
        end,
    {ok, ClosedConn}.

reply(StatusCode, ReplyBody, ReplyHeaders, Conn) ->
    ReplyList =
        case is_list(ReplyBody) of
            true -> ReplyBody;
            false -> [ReplyBody]
        end,
    FullReply = [
        [
            <<"HTTP/1.1 ">>,
            code_to_status_string(StatusCode),
            <<"\r\n">>,
            ReplyHeaders,
            <<"\r\n">>
        ]
        | ReplyList
    ],
    case send_reply(Conn, FullReply) of
        ok ->
            {ok, Conn};
        {error, _} ->
            close(Conn),
            ClosedConn = [{closed, true} | Conn],
            {ok, ClosedConn}
    end.

%% @private Send an iolist to the connection socket, dispatching on the
%% connection transport (gen_tcp or ssl).
send(Conn, Data) ->
    Socket = proplists:get_value(socket, Conn),
    case proplists:get_value(transport, Conn) of
        ssl -> ssl:send(Socket, Data);
        gen_tcp -> gen_tcp:send(Socket, Data)
    end.

%% @private Close the connection socket, dispatching on the connection
%% transport (gen_tcp or ssl).
close(Conn) ->
    Socket = proplists:get_value(socket, Conn),
    case proplists:get_value(transport, Conn) of
        ssl -> ssl:close(Socket);
        gen_tcp -> gen_tcp:close(Socket)
    end.

send_reply(Conn, [Chunk | Tail]) when is_list(Chunk) orelse is_binary(Chunk) ->
    case send(Conn, Chunk) of
        ok -> send_reply(Conn, Tail);
        {error, _} = ErrorTuple -> ErrorTuple
    end;
send_reply(_Conn, []) ->
    ok;
send_reply(Conn, IOData) ->
    send(Conn, IOData).

code_to_status_string(200) ->
    <<"200 OK">>;
code_to_status_string(404) ->
    <<"404 Not Found">>;
code_to_status_string(Code) ->
    [erlang:integer_to_binary(Code), <<" NotOK">>].

parse_query_string(L) ->
    parse_query_string(L, key, [], []).

parse_query_string([$+ | Tail], State, Acc, Data) ->
    parse_query_string([$\s | Tail], State, Acc, Data);
parse_query_string([$%, Hex1, Hex2 | Tail], State, Acc, Data) ->
    Char = (hex_char_to_n(Hex1) bsl 4) bor hex_char_to_n(Hex2),
    parse_query_string([Char | Tail], State, Acc, Data);
parse_query_string([$& | Tail], value, Acc, [LastKey | Data]) ->
    NewData = [{LastKey, reverse(Acc)} | Data],
    parse_query_string(Tail, key, [], NewData);
parse_query_string([$= | Tail], key, Acc, Data) ->
    parse_query_string(Tail, value, [], [reverse(Acc) | Data]);
parse_query_string([], value, Acc, [LastKey | Data]) ->
    [{LastKey, reverse(Acc)} | Data];
parse_query_string([C | Tail], State, Acc, Data) ->
    parse_query_string(Tail, State, [C | Acc], Data).

hex_char_to_n(N) when N >= $0 andalso N =< $9 ->
    N - $0;
hex_char_to_n(N) when N >= $a andalso N =< $f ->
    (N - $a) + 10;
hex_char_to_n(N) when N >= $A andalso N =< $F ->
    (N - $A) + 10.

split(L) ->
    Tokens = split(L, [], []),
    TrimmedTokens =
        case Tokens of
            [[] | T] -> T;
            AlreadyTrimmed -> AlreadyTrimmed
        end,
    [_H | T2] = reverse(TrimmedTokens),
    T2.

split([], TokenAcc, Acc) ->
    [reverse(TokenAcc) | Acc];
split([$/ | T], TokenAcc, Acc) ->
    split(T, [], [reverse(TokenAcc) | Acc]);
split([H | T], TokenAcc, Acc) ->
    split(T, [H | TokenAcc], Acc).

parse_http([], {waiting_body, [], Data}) ->
    {got_request, Data};
parse_http([], {in_body, Acc, Data}) ->
    {got_request, [{body_chunk, reverse(Acc)} | Data]};
parse_http([], StateAndData) ->
    {need_more, StateAndData};
parse_http([$\n | Tail], {{waiting_lf, NextState}, [], Data}) ->
    parse_http(Tail, {NextState, [], Data});
parse_http([C | Tail], {waiting_request_line, [], []}) ->
    parse_http(Tail, {in_method, [C], []});
parse_http([$\s | Tail], {in_method, Acc, []}) ->
    parse_http(Tail, {waiting_uri, [], [{method, reverse(Acc)}]});
parse_http([C | Tail], {in_method, Acc, []}) ->
    parse_http(Tail, {in_method, [C | Acc], []});
parse_http([C | Tail], {waiting_uri, [], Data}) ->
    parse_http(Tail, {in_uri, [C], Data});
parse_http([$\s | Tail], {in_uri, Acc, Data}) ->
    parse_http(Tail, {waiting_http_version, [], [{uri, reverse(Acc)} | Data]});
parse_http([C | Tail], {in_uri, Acc, Data}) ->
    parse_http(Tail, {in_uri, [C | Acc], Data});
parse_http([C | Tail], {waiting_http_version, [], Data}) ->
    parse_http(Tail, {in_http_version, [C], Data});
parse_http([$\r | Tail], {in_http_version, Acc, Data}) ->
    parse_http(Tail, {{waiting_lf, waiting_headers}, [], [{http_version, reverse(Acc)} | Data]});
parse_http([C | Tail], {in_http_version, Acc, Data}) ->
    parse_http(Tail, {in_http_version, [C | Acc], Data});
parse_http([$\r | Tail], {waiting_headers, [], Data}) ->
    parse_http(Tail, {{waiting_lf, waiting_body}, [], Data});
parse_http([C | Tail], {waiting_headers, [], Data}) ->
    parse_http(Tail, {in_header, [C], Data});
parse_http([$\r | Tail], {in_header, Acc, Data}) ->
    parse_http(Tail, {{waiting_lf, waiting_headers}, [], [{header, reverse(Acc)} | Data]});
parse_http([C | Tail], {in_header, Acc, Data}) ->
    parse_http(Tail, {in_header, [C | Acc], Data});
parse_http([C | Tail], {waiting_body, [], Data}) ->
    parse_http(Tail, {in_body, [C], Data});
parse_http([C | Tail], {in_body, Acc, Data}) ->
    parse_http(Tail, {in_body, [C | Acc], Data});
parse_http([C | Tail], {_, _Acc, Data}) ->
    erlang:display({consume, [C]}),
    parse_http(Tail, {consume, [], Data});
parse_http(Input, StateTuple) ->
    erlang:display({cannot_process, Input, StateTuple}).

reverse(L) -> reverse(L, []).

reverse([], Acc) ->
    Acc;
reverse([H | T], Acc) ->
    reverse(T, [H | Acc]).
