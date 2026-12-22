# #3178 - remote ec2_instance rejects __krikri_remote_tty before the boto3 gate

- Issue: https://github.com/weirdbricks/krikri/issues/3178
- Class: structured-output + error-text divergence in the amazon.aws
  ec2_instance task over a non-local connection.

**What diverged.** The role's `ec2_instance` task failed on real ansible at
AnsibleAWSModule's boto3 import gate ("Failed to import the required Python
library (botocore and boto3) ..."), while krikri failed earlier in argument-spec
validation with `Unsupported parameters for (ec2_instance) module:
__krikri_remote_tty`. The executor attaches `__krikri_remote_tty` to every
remote dispatch so the spawn plugins can manufacture ssh's controlling terminal
(issue #1728), but `AwsModuleArgs.internal_key?` only knew the `_ansible_*`
namespace and a short hand-kept list of engine keys, so the marker was treated
as a user parameter.

**Why the stub transport.** The marker is injected only on a non-local
connection, and the corpus harness runs every case with `-c local`.
`flags.txt` overrides that with `-c ssh`, and `inventory.ini` points
`ansible_ssh_executable` at `fake-ssh`, which runs the "remote" command on this
same machine (the same shape as issue #2976's case). `python-no-boto` pins an
interpreter without botocore/boto3 so the boto3 gate is the reachable failure.

**Fix.** `AwsModuleArgs` and every other argument-spec validator now share
`PluginHelpers::InternalParams.key?`, which owns the full engine-internal key
namespace (including `__krikri_remote_tty` and the pty/cleanup/session
markers). The ec2_instance plugin therefore passes validation and reaches the
boto3 gate with real's exact message.

**Fixture.** `collections/ansible_collections/amazon/aws` is the pinned
amazon.aws 10.1.1 module closure the payload build needs before the gate runs
(see `3118-aws-error-surface/NOTES.md`); 10.1.1 still imports `_text`, so both
engines print the same deprecation trailer for this case.
