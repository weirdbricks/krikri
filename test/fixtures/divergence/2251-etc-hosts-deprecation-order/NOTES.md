# 2251 - the two deprecation blocks one template render prints came out swapped

- Issue: https://github.com/weirdbricks/krikri/issues/2251
- Role: `mrlesmithjr.etc-hosts` (ubuntu), round round29937478, krikri 0.9.3404.

## What diverged

The role's `templates/etc/hosts.j2` reads a top-level fact alias
(`ansible_domain`, line 4) and the deprecated `play_hosts` magic variable
(line 41) in the SAME root frame, so one `template:` render trips both
deprecation tags. Real ansible-core reports tripped tags in first-access
order, and a jinja2 frame resolves every name it loads at frame entry, in
first-occurrence order - `ansible_domain` before `play_hosts` here. Krikri
probed `play_hosts` before the fact alias and printed its block first, so
the cold and warm transcripts differed only in those two blocks' order
(1706 B each side).

The order is not "facts before play_hosts" in general: a file whose only
root-frame load is `play_hosts`, with the fact reads inside a loop body
that resolves later, prints the play_hosts block first (live-verified
against 2.21.6). The engine now records each kind's first read during one
AST walk (whose visit order is that frame-entry/access order) and emits
the blocks in it.

## Case

The role's `main | updating /etc/hosts (localhost)` task with its template
copied verbatim; only the `dest` (into the scratch tree) and `become` are
adapted, and the role's `defaults/main.yml` values move into play vars since
a play-level task has no role to inherit them from. `--check` keeps the
render from writing anything.
