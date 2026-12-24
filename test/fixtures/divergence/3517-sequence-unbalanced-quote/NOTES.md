# 3517 - sequence term with an unbalanced quote

- Issue: https://github.com/weirdbricks/krikri/issues/3517

## What diverged

The sequence lookup's key=value parser (one of the drifted copies, see
3517-csvfile-split-search-keys) never reported an unbalanced quote; it
ran the term through. Real ansible-core 2.21.6's split_args refuses it
with "failed at splitting arguments, either an unbalanced jinja2 block
or quotes", which fails the task.

## What this case pins

The sequence term `start=1 end=3 format='x`, which the shared parser now
refuses with the splitter's own message.
