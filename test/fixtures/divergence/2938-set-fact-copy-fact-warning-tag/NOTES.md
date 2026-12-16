# #2938 - a fact read after a set_fact copy of a fact lost its warning

- Issue: https://github.com/weirdbricks/krikri/issues/2938
- Role: jetune.docker, its recap lines and defaults copied verbatim
- Class: output gap (one `INJECT_FACTS_AS_VARS` block missing from the recap
  task; the role's later `get_url` then printed it, so it looked moved)

The recap list reads `uname`, a `set_fact` copy of `ansible_system`, and then
`docker_compose_url`, whose default reads `ansible_system` itself. ansible
records the first access per deprecation tag in one templating operation. The
stored copy carries its own tag, so real prints a block for each. krikri kept
one claim per operation and dropped the second.

The role's task names and its other set_fact keys read distribution facts,
which differ per host, so they are left out.
