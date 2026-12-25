require "../minitest_helper"
require "./cli_test_helpers"

describe "krikri-playbook CLI (--check mode)" do
  include CLITestSupport

  # minitest's describe/it macros cannot expand inside a runtime block,
  # and `it` names cannot interpolate, so testing/*.yml fixtures are
  # unrolled into one static it each.
  it "runs test-apt.yml to completion" do
    status, output = run_playbook("test-apt.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-async-quick.yml to completion" do
    # Own HOME, so its ~/.ansible_async jobs can't be swept by anything
    # else on the host (see the async/poll/async_status test below).
    home = PluginSpecHelper.tmp_path("home")
    Dir.mkdir_p(home)
    status, output = run_playbook("test-async-quick.yml", env: {"HOME" => home})

    assert_check_smoke(status, output)
  end

  it "runs test-become-quick.yml to completion" do
    status, output = run_playbook("test-become-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-notify-quick.yml to completion" do
    status, output = run_playbook("test-block-notify-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-skip-prefix-role.yml to completion" do
    status, output = run_playbook("test-block-skip-prefix-role.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-block-skip-prefix.yml to completion" do
    status, output = run_playbook("test-block-skip-prefix.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-changed-when-quick.yml to completion" do
    status, output = run_playbook("test-changed-when-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-command-argv.yml to completion" do
    status, output = run_playbook("test-command-argv.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-command.yml to completion" do
    status, output = run_playbook("test-command.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-connection-local-quick.yml to completion" do
    status, output = run_playbook("test-connection-local-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-copy-quick.yml to completion" do
    status, output = run_playbook("test-copy-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-copy.yml to completion" do
    status, output = run_playbook("test-copy.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-cron-authorized-key-quick.yml to completion" do
    status, output = run_playbook("test-cron-authorized-key-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-debug-quick.yml to completion" do
    status, output = run_playbook("test-debug-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-delegate-loop-item-quick.yml to completion" do
    status, output = run_playbook("test-delegate-loop-item-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-delegate-run-once-quick.yml to completion" do
    status, output = run_playbook("test-delegate-run-once-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-docker-quick.yml to completion" do
    status, output = run_playbook("test-docker-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-dynamic-inventory-quick.yml to completion" do
    status, output = run_playbook("test-dynamic-inventory-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-error-handling-quick.yml to completion" do
    status, output = run_playbook("test-error-handling-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-error-handling-unrescued.yml to completion" do
    status, output = run_playbook("test-error-handling-unrescued.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-explicit-localhost-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-explicit-localhost-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-fact-precedence-quick.yml to completion" do
    status, output = run_playbook("test-fact-precedence-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-facts-simple.yml to completion" do
    status, output = run_playbook("test-facts-simple.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-facts.yml to completion" do
    status, output = run_playbook("test-facts.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-forks-quick.yml to completion" do
    status, output = run_playbook("test-forks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gather-facts-false-quick.yml to completion" do
    status, output = run_playbook("test-gather-facts-false-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gather-facts-true-quick.yml to completion" do
    status, output = run_playbook("test-gather-facts-true-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-gathering-smart-quick.yml to completion" do
    status, output = run_playbook("test-gathering-smart-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-group-host-vars-quick.yml to completion" do
    status, output = run_playbook("test-group-host-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-groups-quick.yml to completion" do
    status, output = run_playbook("test-groups-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-hostvars-cache-invalidation-quick.yml to completion" do
    status, output = run_playbook("test-hostvars-cache-invalidation-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-idempotent.yml to completion" do
    status, output = run_playbook("test-idempotent.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-implicit-localhost-hostvars-quick.yml to completion" do
    status, output = run_playbook("test-implicit-localhost-hostvars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-role-okcount-quick.yml to completion" do
    status, output = run_playbook("test-include-role-okcount-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-role-quick.yml to completion" do
    status, output = run_playbook("test-include-role-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-noskip-fail.yml to completion" do
    status, output = run_playbook("test-include-vars-noskip-fail.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-quick.yml to completion" do
    status, output = run_playbook("test-include-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-register.yml to completion" do
    status, output = run_playbook("test-include-vars-register.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-include-vars-relative-path.yml to completion" do
    status, output = run_playbook("test-include-vars-relative-path.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-limit-hosts.yml to completion" do
    status, output = run_playbook("test-limit-hosts.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-lineinfile-quick.yml to completion" do
    status, output = run_playbook("test-lineinfile-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-counting.yml to completion" do
    status, output = run_playbook("test-loop-counting.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-quick.yml to completion" do
    status, output = run_playbook("test-loop-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-loop-unknown-filter.yml to completion" do
    status, output = run_playbook("test-loop-unknown-filter.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-magic-vars-quick.yml to completion" do
    status, output = run_playbook("test-magic-vars-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-clear-facts-quick.yml to completion" do
    status, output = run_playbook("test-meta-clear-facts-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-clear-host-errors-quick.yml to completion" do
    status, output = run_playbook("test-meta-clear-host-errors-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-host-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-host-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-play-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-play-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-end-role-quick.yml to completion" do
    status, output = run_playbook("test-meta-end-role-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-flush-handlers-quick.yml to completion" do
    status, output = run_playbook("test-meta-flush-handlers-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-meta-noop-quick.yml to completion" do
    status, output = run_playbook("test-meta-noop-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-block-quick.yml to completion" do
    status, output = run_playbook("test-multihost-block-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-multihost-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-multihost-looped-include-tasks-quick.yml to completion" do
    status, output = run_playbook("test-multihost-looped-include-tasks-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-mysql-quick.yml to completion" do
    status, output = run_playbook("test-mysql-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-nested-loop-in-include-quick.yml to completion" do
    status, output = run_playbook("test-nested-loop-in-include-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-nested-role-parent-chain-quick.yml to completion" do
    status, output = run_playbook("test-nested-role-parent-chain-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-package.yml to completion" do
    status, output = run_playbook("test-package.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-postgresql-quick.yml to completion" do
    status, output = run_playbook("test-postgresql-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-query-first-found-loop.yml to completion" do
    status, output = run_playbook("test-query-first-found-loop.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-remote.yml to completion" do
    status, output = run_playbook("test-remote.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-roles-quick.yml to completion" do
    status, output = run_playbook("test-roles-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-run-once-fail-quick.yml to completion" do
    status, output = run_playbook("test-run-once-fail-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-service.yml to completion" do
    status, output = run_playbook("test-service.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-set-fact-quick.yml to completion" do
    status, output = run_playbook("test-set-fact-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-strict-undefined-module-arg.yml to completion" do
    status, output = run_playbook("test-strict-undefined-module-arg.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-task-vars-lazy-quick.yml to completion" do
    status, output = run_playbook("test-task-vars-lazy-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-debug.yml to completion" do
    status, output = run_playbook("test-template-debug.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-idempotent.yml to completion" do
    status, output = run_playbook("test-template-idempotent.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-simple.yml to completion" do
    status, output = run_playbook("test-template-simple.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-src-baked-in-prefix.yml to completion" do
    status, output = run_playbook("test-template-src-baked-in-prefix.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template-src-no-templates-dir.yml to completion" do
    status, output = run_playbook("test-template-src-no-templates-dir.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-template.yml to completion" do
    status, output = run_playbook("test-template.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-unarchive-role-files.yml to completion" do
    status, output = run_playbook("test-unarchive-role-files.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-vars-context-cache-quick.yml to completion" do
    status, output = run_playbook("test-vars-context-cache-quick.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-with-first-found-custom-loop-var.yml to completion" do
    status, output = run_playbook("test-with-first-found-custom-loop-var.yml")

    assert_check_smoke(status, output)
  end

  it "runs test-with-first-found-custom-paths.yml to completion" do
    status, output = run_playbook("test-with-first-found-custom-paths.yml")

    assert_check_smoke(status, output)
  end

  it "runs the localhost fixture in check mode without making changes" do
    status, output = run_playbook("test-debug-quick.yml")

    status.success?.must_equal(true)
    # ansible-playbook 2.19.11 prints no check-mode banner at all;
    # its check mode is visible only through the command: task's own
    # "skipping: [localhost]" line (command: never runs under --check).
    output.must_include("skipping: [localhost]")
    output.must_include("ok: [localhost]")
    # The check-mode skip must display as a genuine "skipping:" line
    # (full result shape, skipped: true), not a disguised "ok:" - see
    # the strict-undefined templating describe below for why the
    # result shape matters.
  end
end
