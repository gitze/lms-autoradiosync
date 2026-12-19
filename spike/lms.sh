#!/bin/sh
# lms.sh <playerid|""> <cmd> [args...]  -> JSON-RPC call to the spike server
p="$1"; shift
args=$(printf '"%s",' "$@"); args="[${args%,}]"
curl -s -m 10 http://127.0.0.1:${LMS_PORT:-9000}/jsonrpc.js -d "{\"id\":1,\"method\":\"slim.request\",\"params\":[\"$p\",$args]}"
echo
