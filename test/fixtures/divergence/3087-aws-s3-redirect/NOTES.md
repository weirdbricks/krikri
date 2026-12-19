# 3087 - aws_s3 refused at load though amazon.aws redirects it to s3_object

- Issue: https://github.com/weirdbricks/krikri/issues/3087
- Class: tier-1 behaviour (load-time refusal; wrong exit code and zero tasks run)

## What diverged

A `when: false`-gated bare `aws_s3:` task made krikri refuse the whole
playbook at load (rc=4, `couldn't resolve module/action 'aws_s3'`) where real
ansible skipped the task and ran the play (rc=0). The same happened with the
FQCN `amazon.aws.aws_s3:`.

## Why

`CollectionIndex::CAPTURED_RELEASE_ABSENT_MODULES` listed
`amazon.aws.aws_s3` as a probed absent module on the premise that amazon.aws
2.0 removed it. Both 10.1.1 and 11.5.1 ship `plugins/modules/s3_object.py`
and `plugins/action/s3_object.py` with `plugin_routing` entries redirecting
`aws_s3` to `amazon.aws.s3_object`, so real resolves both spellings. The
baked amazon.aws record has an empty path tree, so `aws_s3` now stays
undecidable like the collection's other modules instead of a definitive miss.

## Fixture

`playbook.yml` is the issue's minimal repro and `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6 (509 bytes,
exit 0).
