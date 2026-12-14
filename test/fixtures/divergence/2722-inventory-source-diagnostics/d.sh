#!/bin/sh
# The issue's script; _meta.hostvars keeps the transcript from also
# carrying real's deprecation warning about collecting host vars with
# --host, which is an unrelated, already-filed gap.
if [ "$1" = "--list" ]; then
cat <<'JSON'
{"web": {"hosts": ["w1"], "vars": {"tier": "front"}}, "_meta": {"hostvars": {"w1": {"ansible_connection": "local"}}}}
JSON
fi
