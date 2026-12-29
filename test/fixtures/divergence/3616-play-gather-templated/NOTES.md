# #3616 - play-level gather_facts/gather_subset/gather_timeout/fact_path are templated

- Issue: https://github.com/weirdbricks/krikri/issues/3616


Real Play.post_validate templates the always-post-validated gather keywords against
play vars/vars_files/extra vars (and the implicit gather task sees the rendered
fact_path). Pins templated true/false gather_facts, gather_subset, gather_timeout and
a templated fact_path reading a local fact.
