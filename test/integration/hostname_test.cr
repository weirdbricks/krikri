require "../minitest_helper"

# hostname plugin (ansible.builtin.hostname) integration tests.
#
# Safety: this must never actually change the live system hostname. So:
# - The "no change" case feeds the *current* hostname (read-only).
# - The "would change" case uses check_mode (no hostnamectl/hostname call).
# - We only ever assert against facts derived from the system hostname
#   (System.hostname - the same gethostname call the fact gatherer itself
#   uses) or the static input, never by mutating state the host didn't
#   already have.

describe "hostname plugin" do
  it "fails with a clear message when name is missing" do
    result = PluginSpecHelper.run("hostname", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("missing required arguments: name")
  end

  it "reports no change when name already equals the current hostname (read-only)" do
    current = System.hostname
    result = PluginSpecHelper.run("hostname", {"name" => current})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Ansible 2.19.11's success result carries no msg key at all
    # (live-verified registered shape: changed, name, ansible_facts,
    # failed) - the old "hostname is already X" msg was krikri-only.
    result["msg"]?.must_equal(nil)
    result["name"].as_s.must_equal(current)
    # Facts come back at the result top level, matching Ansible.
    result["ansible_facts"]["ansible_hostname"].as_s.must_equal(current)
    result["ansible_facts"]["ansible_nodename"].as_s.must_equal(current)
  end

  it "reports it would change the hostname in check_mode, without touching the live hostname" do
    target = "krikri-playbook-hostname-spec-target"
    before = System.hostname

    result = PluginSpecHelper.run("hostname", {"name" => target, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Ansible's check-mode registered shape: changed, name, ansible_facts,
    # diff, failed - no msg (live-verified).
    result["msg"]?.must_equal(nil)
    result["name"].as_s.must_equal(target)
    result["diff"].as_h.keys.must_equal(["after", "before"])
    # Ansible's diff holds two plain strings the diff callback unifies
    # into `-hostname = old` / `+hostname = new`, not a facts map
    # (live-verified vs 2.21.6).
    result["diff"]["after"].as_s.must_equal("hostname = #{target}\n")
    result["diff"]["before"].as_s.starts_with?("hostname = ").must_equal(true)
    result["diff"]["before"].as_s.ends_with?("\n").must_equal(true)
    result["ansible_facts"]["ansible_hostname"].as_s.must_equal(target)
    result["ansible_facts"]["ansible_nodename"].as_s.must_equal(target)
    # Live hostname is untouched in check_mode.
    System.hostname.must_equal(before)
  end

  it "does not touch the live hostname when the name differs but check_mode is off AND it's already set (still read-only)" do
    # Belt-and-braces: re-run the no-change path with check_mode explicitly
    # off to ensure even the non-check path is a no-op when nothing differs.
    current = System.hostname
    result = PluginSpecHelper.run("hostname", {"name" => current, "_ansible_check_mode" => "false"})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    System.hostname.must_equal(current)
  end

  # The kpg harness compares a `--check --diff` run's console bytes across
  # two different containers, and this hunk's before side is the run
  # host's own name: podman gives each engine's container its own default
  # 12-hex hostname, so the two sides describe two different machines and
  # can never agree - two real ansible runs in two containers disagree the
  # same way (kpg issue #1547). Everything around the value is fixed, so a
  # mask can anchor on `hostname = ` plus that value; this pins the shape
  # and that the value is the run host's own hostname, never one derived
  # from the requested `name`.
  it "prints the run host's own hostname as the --diff before value" do
    target = "krikri-playbook-hostname-diff-spec"
    playbook = PluginSpecHelper.tmp_path("hostname_check_diff.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.hostname:
              name: #{target}
      YAML
    engine = File.expand_path("../../bin/krikri-playbook", __DIR__)
    inventory = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)

    output = IO::Memory.new
    status = Process.run(engine, ["-i", inventory, "--check", "--diff", playbook], output: output, error: output)

    status.success?.must_equal(true, output.to_s)
    output.to_s.must_include(
      "--- before\n+++ after\n@@ -1 +1 @@\n" \
      "-hostname = #{System.hostname}\n" \
      "+hostname = #{target}\n"
    )
  end

  # The kpg playbook that surfaced this (issue #1552) delegates the hostname
  # task to a second host with delegate_facts, so the diff's before side must
  # still be the machine that runs the module - the run host's own live name -
  # not the delegated host's inventory name and not one derived from `name`,
  # which is the value the harness mask anchors on. The `[a -> b]` marker on
  # the result line is Ansible's delegation rendering and must survive the
  # diff.
  it "keeps the run host's own hostname on the --diff before side of a delegated task" do
    target = "krikri-playbook-hostname-delegated-spec"
    playbook = PluginSpecHelper.tmp_path("hostname_delegated_check_diff.yml")
    File.write(playbook, <<-YAML)
      - hosts: hostone
        gather_facts: false
        tasks:
          - name: delegated hostname
            ansible.builtin.hostname:
              name: #{target}
            register: delegated_hostname
            ignore_errors: true
            delegate_to: hosttwo
            delegate_facts: true
      YAML
    engine = File.expand_path("../../bin/krikri-playbook", __DIR__)
    inventory = File.expand_path("../fixtures/inventory-two-local-hosts.ini", __DIR__)

    output = IO::Memory.new
    status = Process.run(engine, ["-i", inventory, "--check", "--diff", playbook], output: output, error: output)

    status.success?.must_equal(true, output.to_s)
    output.to_s.must_include(
      "--- before\n+++ after\n@@ -1 +1 @@\n" \
      "-hostname = #{System.hostname}\n" \
      "+hostname = #{target}\n"
    )
    output.to_s.must_include("changed: [hostone -> hosttwo]")
  end
  # Issue #2537: the bare crash brief and the explicit-null conversion are
  # AnsibleModule-level shapes (NotImplementedError with no message;
  # check_type_str(None) == ""). Both verified live vs 2.21.6: generic
  # registers {"changed": false, "failed": true, "exception": ...,
  # "msg": "Task failed: Module failed."} and name: null in check mode
  # reports the empty name with a diff after="hostname = \n".
  it "renders use: generic as the bare module-crash brief" do
    result = PluginSpecHelper.run("hostname", {"name" => "somename", "use" => "generic"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed.")
  end

  it "converts an explicit null name to the empty hostname (check mode)" do
    # Null counts as GIVEN (check_required_arguments tests key
    # presence) and check_type_str converts None to "", so on a host
    # whose openrc permanent file is missing (reads "") the empty name
    # is a no-change - what matters is that null does NOT fail the
    # required check and echoes "" (live-verified vs 2.21.6, where the
    # corpus case pins the would-change shape against this host).
    result = PluginSpecHelper.run_raw("hostname", {
      "name"                => JSON::Any.new(nil),
      "use"                 => JSON::Any.new("openrc"),
      "_ansible_check_mode" => JSON::Any.new("true"),
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["name"].as_s.must_equal("")
    result["ansible_facts"]["ansible_nodename"].as_s.must_equal("")
  end

  # Issue #2537: check_type_str stringifies a YAML container with
  # Python str() - the repr - where the comma-joined/JSON wire echoed
  # "a,b" / compact JSON. Live-verified vs 2.21.6 for both shapes.
  it "reprs a dict name like Python str() (check mode)" do
    result = PluginSpecHelper.run_raw("hostname", {
      "name"                => JSON.parse(%({"a":"b"})),
      "use"                 => JSON::Any.new("openrc"),
      "_ansible_check_mode" => JSON::Any.new("true"),
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["name"].as_s.must_equal("{'a': 'b'}")
    result["ansible_facts"]["ansible_nodename"].as_s.must_equal("{'a': 'b'}")
  end

  # Issue #2537: freebsd/openbsd/solaris run their real strategies on
  # Linux in Ansible (hostname command reads, /etc/myname and
  # /etc/rc.conf.d/hostname files, the svccfg shell read). These specs
  # pin the check-mode shapes with the host's own inputs only - the real
  # mode order is pinned by the stub-binary specs in
  # hostname_strategies_test.cr, never by mutating the live hostname.
  it "runs the freebsd strategy in check mode (hostname command read)" do
    result = PluginSpecHelper.run("hostname", {"name" => "somename", "use" => "freebsd", "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["diff"]["after"].as_s.must_equal("hostname = somename\n")
  end

  it "runs the openbsd strategy in check mode (hostname command read)" do
    result = PluginSpecHelper.run("hostname", {"name" => "somename", "use" => "openbsd", "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["diff"]["after"].as_s.must_equal("hostname = somename\n")
  end

  it "fails the solaris permanent read on the missing svccfg (check mode)" do
    skip "host carries /usr/sbin/svccfg" if File.exists?("/usr/sbin/svccfg")
    result = PluginSpecHelper.run("hostname", {"name" => "somename", "use" => "solaris", "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Command failed rc=127")
    result["msg"].as_s.must_include("/usr/sbin/svccfg: not found")
  end
end
