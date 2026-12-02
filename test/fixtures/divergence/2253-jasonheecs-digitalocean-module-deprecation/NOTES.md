# jasonheecs.digitalocean: the digital_ocean module's load-time deprecation

- issue: #2253
- role: jasonheecs.digitalocean (ubuntu, 1.2.0)
- round: round29937567 (krikri 0.9.3404, commit 5cf343cad8ec)
- phase: check (`--check`)
- task: `Register SSH key` (`tasks/main.yml:27`, the bare `digital_ocean:`)
- divergence: real ansible prints community.digitalocean's plugin-routing
  deprecation for `digital_ocean` at task-load time, before the PLAY banner;
  krikri printed nothing, so the check transcript lost three lines:

  ```
  [DEPRECATION WARNING]: community.digitalocean.digital_ocean has been deprecated. see plugin documentation for details. This feature will be removed from collection 'community.digitalocean' version 2.0.0.
  Origin: <unknown>

  community.digitalocean.digital_ocean
  ```

  The role's bare spelling is what makes the block position-less: real's
  loader resolves `digital_ocean` through ansible_builtin_runtime.yml onto
  community.digitalocean.digital_ocean, and a rebuilt name loses the YAML
  tag, so the Origin prints as `<unknown>` with the resolved FQCN as its
  excerpt (the same shape as the bare `mysql_db:` block, issue #973).
  community.digitalocean's routing entry has a `deprecation` and no
  `redirect`, which is why the redirect-deprecation table missed it.
- round versions: krikri 0.9.3404, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations, all of them about running the role's failing play on localhost:

- the role's `Install pip` task (`apt: name=python-pip`) is what failed in
  the round, and it is what makes the play stop BEFORE the deprecated task is
  reached while real still warns at load time. Real apt in `--check` reads
  the host's package cache, so replaying it would pin this box's package
  lists; the case replaces it with an explicit `fail:` carrying the message
  the round recorded ("No package matching 'python-pip' is available").
  Keeping the play from reaching the `digital_ocean` task also keeps krikri's
  unimplemented-module notice out of both transcripts.
- `Register SSH key` itself is the role task verbatim, including its
  `register:`/`ignore_errors:`/`environment:` keywords; the role's
  `defaults/main.yml` values for the three templated parameters are play vars
  here, since this directory carries no role tree. They are never templated -
  the play has already stopped - they only keep the task self-contained.
- `inventory.ini` pins the interpreter on the `[local]` host, the only
  spelling both engines read alike (the `fail:` action runs as a module).

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2253-jasonheecs-digitalocean-module-deprecation
