# #2460 - aws_secret lookup: "Unable to locate credentials" with an SSO profile

- Issue: https://github.com/weirdbricks/krikri/issues/2460
- Trigger: `lookup('amazon.aws.aws_secret', ..., aws_profile='my-sso-profile')`
  under krikri, with credentials resolvable only through the AWS shared
  config/credentials files (`aws_profile` option or `AWS_PROFILE`)
- Class: missing feature - krikri's native lookup only consulted the
  lookup's explicit keys and the AWS_* environment variables, so every
  profile-resolved credential (static file keys, credential_process,
  SSO) failed with `Failed to retrieve secret: Unable to locate credentials`
  while real ansible resolved the profile through botocore.

**What diverged.** With `aws_profile='sso-fake'` (a profile defined in
`~/.aws/config` with `sso_start_url`/`sso_region`/`sso_account_id`/
`sso_role_name` and an SSO token in `~/.aws/sso/cache`), real
ansible-playbook resolves the profile's role credentials - here the cached
token is expired, so botocore fails the resolution with
`The SSO session associated with this profile has expired or is otherwise
invalid. To refresh this SSO session run aws sso login with the
corresponding profile.` and the task fails with that message (rc=2). krikri
never looked at the shared files at all and failed with `Failed to retrieve
secret: Unable to locate credentials` instead.

**Fixture.** The issue's own repro playbook verbatim (`on_missing='skip'`
does not mask a credential failure - only missing/denied/deleted secrets
are skippable). The case ships its own fake AWS home
(`home/.aws/config` + an expired token at
`home/.aws/sso/cache/<sha1(start_url)>.json`), so no real AWS login or
network call is needed: both engines fail during local credential
resolution before any endpoint is contacted. The playbook-adjacent
`collections/` tree carries a trimmed amazon.aws 10.1.1 (lookup plugin,
its module_utils/plugin_utils imports and doc_fragments) - the lowest
release line whose botocore floor (>= 1.34.0) this box's botocore 1.37.9
satisfies, so real's own "botocore is not supported or tested" warning
stays out of the transcript. `expected.out` was captured from real
ansible-core 2.21.6 by `bin/krikri-capture-case`.

**Fix.** `src/krikri/aws_profile_credentials.cr` resolves the profile
named by `aws_profile`/`profile`/`AWS_PROFILE`/`AWS_DEFAULT_PROFILE`
(default `default`) through `~/.aws/config` (`[profile x]`) and
`~/.aws/credentials` (`[x]`), in botocore's provider order (SSO with the
sha1-keyed token cache plus the portal federation call, static file keys,
`credential_process`, `credential_source=Environment`), after the
lookup's explicit keys and the environment variables like botocore's
chain does. An explicitly named profile missing from both files fails
with botocore's `ProfileNotFound` text as the collection's connect
wrapper shows it (`Couldn't connect to AWS: The config profile (x) could
not be found`); the profile's `region` key also feeds the lookup's
region fallback chain.

The capture also exposed a transcript-shape gap the fix closes: the
collection lookup's `Failed to retrieve secret: ...` text is raised from
inside its `except` block, so ansible's Display walks it as a chained
cause and the finalization chain renders a fourth, Origin-less stanza
(the params stanza shortens to `... The lookup plugin 'x' failed.`).
`executor_vars_context.cr` now splits that wrapped-cause signature the
same way it already splits the test-plugin and lookup-load-failure ones.

Replayed in-process by
`test/integration/divergence_cases/2460-aws-secret-sso-profile.cr`.
