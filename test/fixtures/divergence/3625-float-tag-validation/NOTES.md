# #3625 - float tag validation

- Issue: https://github.com/weirdbricks/krikri/issues/3625

ansible-core 2.21.6 `Taggable._load_tags` comma-splits a scalar string tag
and keeps list items' native scalar types (bool/int/float/date). krikri
stored every tag as a string and flatten_tag_list never split scalar
commas, so scalar comma tags selected nothing while `--tags 2` matched an
int tag; the float/date items later fail Task.post_validate.

`expected.out` captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
