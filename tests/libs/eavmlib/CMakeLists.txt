#
# This file is part of AtomVM.
#
# Copyright 2018 Fred Dushin <fred@dushin.net>
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0 OR LGPL-2.1-or-later
#

project(test_eavmlib)

include(BuildErlang)

set(ERLANG_MODULES
    test_dir
    test_file
    test_ahttp_client
    test_avm_pubsub
    test_http_server
    test_mdns
    test_network
    test_port
    test_subprocess
    test_timer_manager
)

# Self-signed TLS test certificates (tests/certs/).  When present (provided
# with server-side TLS support), they are packed into the test AVM under
# test_http_server/priv/certs/ so the HTTPS test can reference them with
# certfile/keyfile options resolved by the ssl module (atomvm:read_priv/2 on
# AtomVM), and copied under the same relative path in the build directory so
# the BEAM run of the suite (which executes from the build root and uses the
# OTP ssl module) finds them at the same paths.
if(EXISTS ${CMAKE_SOURCE_DIR}/tests/certs/server.pem AND EXISTS ${CMAKE_SOURCE_DIR}/tests/certs/server_key.pem)
    set(TLS_TEST_CERTS_DIR ${CMAKE_CURRENT_BINARY_DIR}/test_http_server/priv/certs)
    file(MAKE_DIRECTORY ${TLS_TEST_CERTS_DIR})
    configure_file(${CMAKE_SOURCE_DIR}/tests/certs/server.pem ${TLS_TEST_CERTS_DIR}/server.pem COPYONLY)
    configure_file(${CMAKE_SOURCE_DIR}/tests/certs/server_key.pem ${TLS_TEST_CERTS_DIR}/server_key.pem COPYONLY)

    file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/test_http_server/priv/certs)
    configure_file(${CMAKE_SOURCE_DIR}/tests/certs/server.pem ${CMAKE_BINARY_DIR}/test_http_server/priv/certs/server.pem COPYONLY)
    configure_file(${CMAKE_SOURCE_DIR}/tests/certs/server_key.pem ${CMAKE_BINARY_DIR}/test_http_server/priv/certs/server_key.pem COPYONLY)

    # Relative paths are resolved by packbeam from the build directory of this
    # CMakeLists, so the entries end up named test_http_server/priv/certs/... in
    # the AVM, as atomvm:read_priv/2 expects.
    set(pack_test_test_eavmlib_extra_files
        test_http_server/priv/certs/server.pem
        test_http_server/priv/certs/server_key.pem
    )
endif()

pack_archive(test_eavmlib_lib ${ERLANG_MODULES})
pack_test(test_eavmlib eavmlib avm_network estdlib etest)
