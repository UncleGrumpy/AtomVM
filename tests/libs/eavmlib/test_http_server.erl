%
% This file is part of AtomVM.
%
% Copyright 2024 Paul Guyot <pguyot@kallisys.net>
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

-module(test_http_server).
-export([test/0, handle_req/3]).

test() ->
    ok = test_chunk(),
    ok = test_chunk_options(inet),
    ok = test_chunk_options(socket),
    ok = test_https_chunk(),
    ok = test_unsupported_options(),
    ok.

test_chunk() ->
    Router = [
        {"*", ?MODULE, []}
    ],
    {ok, Server, _Pid} = http_server:start_server(0, Router),
    try
        {ok, Port} = inet:port(Server),
        {ok, Conn} = connect_client(Port, http, 5),
        try
            {ok, Conn2, _Ref} = ahttp_client:request(Conn, <<"GET">>, <<"/">>, [], undefined),
            ok = loop_passive(Conn2, [])
        after
            ahttp_client:close(Conn)
        end
    after
        ok = http_server:stop(Server)
    end,
    ok.

test_chunk_options(Backend) ->
    Router = [
        {"*", ?MODULE, []}
    ],
    % No `list` option: start_server/3 must add it itself, since the socket
    % backend would otherwise deliver binaries (its default without `list`).
    {ok, Server, _Pid} = http_server:start_server(0, Router, [
        {inet_backend, Backend}, {reuseaddr, true}, {nodelay, true}
    ]),
    try
        {ok, {_Addr, Port}} = inet:sockname(Server),
        {ok, Conn} = connect_client(Port, http, 5),
        try
            {ok, Conn2, _Ref} = ahttp_client:request(Conn, <<"GET">>, <<"/">>, [], undefined),
            ok = loop_passive(Conn2, [])
        after
            ahttp_client:close(Conn)
        end
    after
        ok = http_server:stop(Server)
    end,
    ok.

%% Serve HTTPS with the self-signed test certificates, packed in the AVM as
%% test_http_server/priv/certs/ (read with atomvm:read_priv/2 on AtomVM) and
%% copied under the same relative path in the build directory for the BEAM
%% run.  The client must pass {active, false} explicitly: the AtomVM ssl
%% module requires it (its sockets are always passive).  The self-signed
%% certificate is trusted implicitly with {verify, verify_none}.
%% Skipped when server-side TLS or its test certificates are not available.
test_https_chunk() ->
    case has_server_tls() of
        false ->
            ok;
        true ->
            ok = ssl:start(),
            try
                Router = [
                    {"*", ?MODULE, []}
                ],
                ServerOptions = [
                    {reuseaddr, true},
                    {ssl, [
                        {certfile, "test_http_server/priv/certs/server.pem"},
                        {keyfile, "test_http_server/priv/certs/server_key.pem"},
                        {verify, verify_none}
                    ]}
                ],
                {ok, Server, _Pid} = http_server:start_server(8444, Router, ServerOptions),
                try
                    {ok, Conn} = connect_client(8444, https, 5),
                    try
                        {ok, Conn2, _Ref} = ahttp_client:request(
                            Conn, <<"GET">>, <<"/">>, [], undefined
                        ),
                        ok = loop_passive(Conn2, [])
                    after
                        ahttp_client:close(Conn)
                    end
                after
                    ok = http_server:stop(Server)
                end
            after
                ok = ssl:stop()
            end,
            ok
    end.

has_server_tls() ->
    case erlang:system_info(machine) of
        "BEAM" ->
            case file:read_file("test_http_server/priv/certs/server.pem") of
                {ok, _} -> true;
                _ -> false
            end;
        _ ->
            erlang:function_exported(ssl, listen, 2) andalso
                is_binary(atomvm:read_priv(test_http_server, "certs/server.pem"))
    end.

% Options are validated before listen, so no socket is bound here and the port is arbitrary.
test_unsupported_options() ->
    Router = [
        {"*", ?MODULE, []}
    ],
    % binary in every form
    {error, {unsupported, [binary]}} = http_server:start_server(8083, Router, [
        {nodelay, true}, binary
    ]),
    {error, {unsupported, [{binary, true}]}} = http_server:start_server(8083, Router, [
        {binary, true}
    ]),
    {error, {unsupported, [{mode, binary}]}} = http_server:start_server(8083, Router, [
        {mode, binary}
    ]),
    {error, {unsupported, [{list, false}]}} = http_server:start_server(8083, Router, [
        {list, false}
    ]),
    % passive in every form
    {error, {unsupported, [{active, false}]}} = http_server:start_server(8083, Router, [
        {active, false}
    ]),
    {error, {unsupported, [{active, once}]}} = http_server:start_server(8083, Router, [
        {active, once}
    ]),
    % every unsupported form is reported, in order; valid options are untouched
    {error, {unsupported, [binary, {active, false}]}} = http_server:start_server(8083, Router, [
        binary, {nodelay, true}, {active, false}
    ]),
    {error, {unsupported, [{binary, true}, {active, once}]}} = http_server:start_server(
        8083,
        Router,
        [{binary, true}, {active, once}]
    ),
    % invalid ssl options
    {error, {unsupported, [{ssl, invalid}]}} = http_server:start_server(8083, Router, [
        {ssl, invalid}
    ]),
    {error, {unsupported, [{ssl, []}]}} = http_server:start_server(8083, Router, [
        {ssl, []}, {ssl, []}
    ]),
    {error, {unsupported, [{active, true}]}} = http_server:start_server(8083, Router, [
        {ssl, [{active, true}]}
    ]),
    ok.

connect_client(Port, http, Retries) when Retries > 0 ->
    ConnectResult = ahttp_client:connect(http, "localhost", Port, [{active, false}]),
    case ConnectResult of
        {ok, Conn} ->
            {ok, Conn};
        {error, _} = ConnectError ->
            io:format("Request failed: ~p~n", [ConnectError]),
            connect_client(Port, http, Retries - 1)
    end;
connect_client(Port, https, Retries) when Retries > 0 ->
    % The AtomVM ssl module requires {active, false}; the self-signed test
    % certificate is trusted with {verify, verify_none}.
    ConnectResult = ahttp_client:connect(
        https, "localhost", Port, [{active, false}, {verify, verify_none}]
    ),
    case ConnectResult of
        {ok, Conn} ->
            {ok, Conn};
        {error, _} = ConnectError ->
            io:format("Request failed: ~p~n", [ConnectError]),
            connect_client(Port, https, Retries - 1)
    end.

handle_req("GET", [], Conn) ->
    Body = [34, <<"hello">>],
    http_server:reply(200, Body, Conn).

% http_server doesn't send Content-Length, so ahttp_client doesn't know when it's done and reports closed connection
loop_passive(Conn, AccResp) ->
    case ahttp_client:recv(Conn, 0) of
        {ok, UpdatedConn, Responses} ->
            loop_passive(UpdatedConn, lists:reverse(Responses, AccResp));
        {error, {gen_tcp, closed}} ->
            [{data, _DataRef, <<"\"hello">>}, {status, _StatusRef, 200}] = AccResp,
            ok;
        {error, {ssl, closed}} ->
            [{data, _DataRef, <<"\"hello">>}, {status, _StatusRef, 200}] = AccResp,
            ok
    end.
