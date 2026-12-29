# #3616 - nested vars_files candidate list validates every item

- Issue: https://github.com/weirdbricks/krikri/issues/3616


The offending int inside the nested candidate list reports its own Origin (the item token,
not the list start).
