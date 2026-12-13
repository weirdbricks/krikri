#!/bin/sh
printf 'argc=%s\n' "$#"
i=1
for arg in "$@"; do
  printf 'arg%s=[%s]\n' "$i" "$arg"
  i=$((i+1))
done
