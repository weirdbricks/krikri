require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# Issue #2191 (buluma.sudo): Jinja2 evaluates a `default(...)` filter's
# ARGUMENT lazily - only when the filter's own source is undefined, since
# a missing name is an `Undefined` object that raises on USE, not on
# lookup. Live-verified against ansible-core 2.21.6:
#   {{ defined | default(missing) }}   renders (the argument is untouched)
#   {{ missing | default(missing2) }}  fails naming `missing2`
# The strict `{% %}` block-tag scan raised for the argument in BOTH
# shapes, so the role's `{% set _dist = ansible_facts['distribution'] |
# default(sudo_distribution) %}` (vars/main.yml, where sudo_distribution
# only exists once the facts fallback ran) failed arg finalization on the
# package task that ansible ran green.
describe "strict block-tag scan: a default() argument is only evaluated when its source is undefined" do
  it "leaves a missing argument alone when the source resolves" do
    vars = JSON.parse(%({"pkgs": {"Debian": "sudo"}, "fam": "Debian"})).as_h
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h")

    sub.substitute("{% set p = pkgs[fam] | default(undefined_dist) %}{{ p }}", strict: true)
      .must_equal("sudo")
  end

  it "leaves a missing argument alone when the source is a resolving string key" do
    vars = JSON.parse(%({"facts": {"distribution": "Ubuntu"}})).as_h
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h")

    sub.substitute("{% set d = facts['distribution'] | default(sudo_distribution) %}{{ d }}", strict: true)
      .must_equal("Ubuntu")
  end

  it "still flags the argument when the source itself is undefined" do
    sub = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "h")

    assert_raises_message(Krikri::UndefinedVariableError, /'also_missing' is undefined/) do
      sub.substitute("{% set x = missing_name | default(also_missing) %}{{ x }}", strict: true)
    end
  end
end
