# #3118 - amazon.aws ec2/iam error surface: region wording, as-written name, per-operation wraps, SDK version keys

- Issue: https://github.com/weirdbricks/krikri/issues/3118
- Class: structured-output + error-text divergence in the narrow AWS/EC2
  module family krikri implements natively (ec2_key, ec2_ami_info,
  ec2_instance, ec2_security_group, ec2_vpc_net_info, ec2_vpc_subnet_info,
  iam_user_info)

**What diverged.** With no credentials and no region (the only way these
modules' error surface is reachable without an AWS account), every shape
of the family's failure output differed:

- the missing-region failure: real `boto3_conn`'s NoRegionError handler
  fails with `The <as-written-name> module requires a region and none was
  found in configuration, environment variables or module parameters` -
  the name being `module._name`, which echoes the task's spelling
  (`ec2_key` for a bare task, `amazon.aws.ec2_key` for the FQCN) - where
  krikri raised its own `no AWS region specified (...)` wording. The
  same as-written name renders in the `Unsupported parameters for (X)
  module` message, which krikri spelled with the resolved FQCN for a
  bare task.
- the missing-credentials failure: real fails AT THE CALL whose signing
  needs the credentials, wrapped per operation by amazon.aws's
  `AWSErrorHandler` (`Failed to describe key pairs`, `Failed to list
  users`, `Failed to get user`, `Failed to get group`, `Failed to
  describe security groups`, `Failed to describe vpcs`, `Failed to
  describe subnets`, `Failed to describe instances`) and rendered
  through `fail_json_aws`, which merges `gather_sdk_versions()` into the
  result - the `boto3_version`/`botocore_version` keys every one of
  those failures carries. krikri answered one generic `AWS credentials
  not found (...)` without operation context or version keys.
- the per-module quirks on top of that wrapping: `ec2_key`'s swapped
  `Ec2KeyFailure(e, "error finding keypair")` constructor arguments make
  its render `"<wrapped str>: error finding keypair"`;
  `ec2_vpc_net_info`/`ec2_instance`'s `fail_json_aws(e, msg=...)` stops
  the render at the WRAPPED failure's `.message` (`Unable to describe
  VPCs ['vpc-...']: Failed to describe vpcs`, `Could not describe
  default VPC: Failed to describe vpcs`); `ec2_vpc_subnet_info` has no
  except block at all, so its failure is the module-crash brief `Task
  failed: Module failed: Failed to describe subnets: Unable to locate
  credentials`; `ec2_instance` resolves the DEFAULT SUBNET into its
  lookup filters before the instance lookup (two Describe calls whose
  own renders lead the failure).
- endpoint failures (`endpoint_url` pointed at a dead port) surface as
  botocore's `Could not connect to the endpoint URL: "<url>"` inside the
  same per-operation wraps, which krikri (which ignored `endpoint_url`
  entirely) could not produce.

**What this case pins.** The whole reachable surface in one play: the
region wording for every module of the family (bare + FQCN), the
as-written name in `Unsupported parameters`, the credentials failures
with their per-operation wraps and `boto3_version`/`botocore_version`
keys for every module and every `iam_user_info` lookup mode, the
default-subnet-first call order in `ec2_instance`, the `ec2_vpc_subnet_info`
module-crash brief, and the endpoint-connection wording. Argument-spec
shapes (`value of state must be one of: ...`, `missing required
arguments: name`) already matched and are exercised through the same
tasks' siblings here.

**Fixture.** `collections/ansible_collections/amazon/aws` carries the
pinned release's files the payload build imports (the seven module
files and their `plugins/module_utils` closure, plus MANIFEST.json) -
the playbook-adjacent `collections/` tree is play INPUT and shadows the
box's installed tree, so the recording does not depend on what the box
has installed. The pinned release is amazon.aws 10.1.1 - the release
krikri's plugin wire models (KNOWN_MISSING.md's captured-release note)
and the one whose `ansible.module_utils._text` import deprecations
krikri's module_utils tables reproduce byte-exactly. amazon.aws
11.3.0+ migrated those imports and real prints no deprecation lines
there; the region/credentials/endpoint wordings pinned here are
byte-identical between 10.1.1 and 11.5.1 (source-diffed), so the pin
only decides the deprecation block.

**Not pinned here.** `ec2_ami_info`'s SDK-failure surface cannot be a
corpus case: its `AmiInfoFailure` passes ITSELF to `super().__init__`,
so the module dies in a `RecursionError` while ansible formats the
uncaught exception and the task reports `Module result deserialization
failed: No start of json char found` with a full `module_stderr`
traceback whose payload/tmp paths and payload zip blob differ between
two runs of the SAME real engine. The deterministic fragments (the
msg, the `Action failed: Module result deserialization failed: No start
of json char found` [ERROR] chain, rc 1, the key set) are pinned by
unit tests instead; the traceback content needs a comparison mask to
ever compare. Upstream bug, present in every release through 11.5.1.

**Machine requirements.** The target interpreter needs boto3/botocore
or both engines fail at the boto3 gate instead of reaching these shapes
(`.github/ci/Containerfile` installs `python3-boto3` for it). The
`boto3_version`/`botocore_version` VALUES those failures carry are the
machine's installed SDKs, so the transcript layer masks just those two
values (like the PyYAML version it already masks) - the keys, their
presence and every word around them still compare.

