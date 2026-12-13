# #2411 - thystips.gh_assets: a nested `| mandatory` miss inside a `default(...)` fallback never failed the task

- Issue: https://github.com/weirdbricks/krikri/issues/2411
- Role: `thystips.gh_assets` 1.1.0 (rocky, round round29942648)
- Class: output gap (the whole task error block plus the `fatal:` line)

**What diverged.** The role's vars/main.yml defines
`gh_assets_github_release_endpoint: "{{ gh_assets_github_api }}/repos/{{
gh_assets_src.owner | mandatory }}/{{ gh_assets_src.repo | mandatory
}}/releases"` while its default `gh_assets_src` is `{}`, and tasks/main.yml's
"Get GitHub release details" task passes
`url: "{{ _gh_assets_api_url | default(gh_assets_github_release_endpoint +
'/latest') }}"` to `ansible.builtin.uri`. Real ansible-core 2.21.6 templates
that fallback, reaches the endpoint's own `| mandatory` miss, and fails the
arg finalization with the three-level chain ("... Error while resolving value
for 'url': The filter plugin 'ansible.builtin.mandatory' failed: Mandatory
variable 'owner' not defined."). krikri instead handed uri the fallback's RAW
template text and the module failed with
`unknown url type: '{{ gh_assets_github_api }}/repos/{{ gh_assets_src.owner |
mandatory }}/...'`.

**Why.** Two separate defects on the same shared path.

1. `Krikri.strict_undefined_probe_message` (the ONE emitter every strict
   arg/`when:`/loop-source path asks for "did this expression consume a
   missing value?") treated every non-`Undefined` runtime
   `KrikriJinja::TemplateError` as "no verdict" and returned nil. A nested
   value's mandatory failure arrives exactly that way - the engine re-wraps
   the resolver's `FilterPluginError` as a runtime TemplateError carrying the
   same text - so the failure was demoted, and the caller kept the lenient
   pipeline's output, which for a `default(<templated var> + ...)` fallback
   is the value's raw text. The same demotion silently rendered "undefined"
   for `{{ ep | upper }}`, `{{ ep + '/x' }}` and `{{ ep | default('x') }}`
   (`ep` = the templated endpoint) where real fails all four shapes.
2. The mandatory failure's quoted name was the whole chain source:
   `mandatory_message` was fed `gh_assets_src.owner` and printed
   `Mandatory variable 'gh_assets_src.owner' not defined.`, whereas jinja's
   undefined carries the name of the chain STEP that missed (`owner`).

**Fix.** One constructor, `Krikri.mandatory_filter_error(chain, vars)`, words
and raises the plugin failure for every krikri-side emitter (the
`{{ }}`-span check, the nested-value probe, the strict probe, and the loop
source), deriving the quoted name from the chain step with the same walker
(`Krikri.failing_chain_step_name`) in every case. The strict probe also
recognizes the engine's wrapped form
(`Krikri.mandatory_filter_error_from_wrapped`) instead of discarding it.

**Corpus fit.** `playbook.yml` runs the role as shipped, so the failing task,
its `url:` argument, the role's vars/defaults and the Origin lines are all
verbatim; nothing runs before the failure, so `uri` never touches the
network.

    bin/krikri-capture-case test/fixtures/divergence/2411-thystips-gh-assets-mandatory-owner

`expected.out` is real ansible-core 2.21.6's transcript. Before the fix
krikri printed the `Module failed: unknown url type:` line and no chain.
