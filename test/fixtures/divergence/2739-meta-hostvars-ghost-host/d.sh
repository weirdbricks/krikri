#!/bin/sh
# The issue's script: `ghost` is named only in _meta.hostvars, by no group.
if [ "$1" = "--list" ]; then
cat <<'JSON'
{"web": {"hosts": ["w1"], "vars": {"tier": "front"}}, "_meta": {"hostvars": {"w1": {"a": 1}, "ghost": {"b": 2}}}}
JSON
fi
