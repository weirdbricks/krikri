require "../minitest_helper"
require "../../src/krikri/run_options"
require "../../src/krikri/output_banner"
require "../../src/krikri/profile_tasks"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/task_executor/handler_runner"

private def make_host(name : String = "localhost") : Krikri::Host
  Krikri::Host.new(name, "user", 22)
end

private def make_handler(name : String) : Krikri::Task
  Krikri::Task.new(name, "ansible.builtin.debug")
end

private def fresh_results(host : Krikri::Host) : Hash(String, Hash(String, Int32))
  {host.name => {"ok" => 0, "changed" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0}}
end

private def counting_callback(counter : Array(Int32)) : Proc(Krikri::Task, Krikri::Host, JSON::Any)
  ->(_handler : Krikri::Task, _host : Krikri::Host) {
    counter[0] += 1
    JSON.parse({"changed" => true, "failed" => false}.to_json)
  }
end

describe Krikri::HandlerRunner do
  it "runs a notified handler exactly once" do
    host = make_host
    runner = Krikri::HandlerRunner.new([make_handler("restart service")], [host])
    runner.notify(host, "restart service")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "does not run a handler that was never notified" do
    host = make_host
    runner = Krikri::HandlerRunner.new([make_handler("restart service")], [host])

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(0)
  end

  it "runs each uniquely named handler at most once per host, even across multiple distinct Task objects sharing that name" do
    # Regression: include_role: (possibly looped) dynamically appends new
    # Task objects to @handlers. Two loop iterations of the same role
    # produce two separate Task objects both named "greeted" - without
    # dedup by name, each independently matched the notified set and the
    # handler fired twice for a single notification.
    host = make_host
    runner = Krikri::HandlerRunner.new([make_handler("greeted"), make_handler("greeted")], [host])
    runner.notify(host, "greeted")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "supports appending handlers after construction (used by include_role:)" do
    host = make_host
    runner = Krikri::HandlerRunner.new([] of Krikri::Task, [host])
    runner.handlers.concat([make_handler("dynamic handler")])
    runner.notify(host, "dynamic handler")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "fires a handler notified by its listen: topic" do
    host = make_host
    handler = make_handler("restart web")
    handler.listen = ["web services restarted"]
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "web services restarted")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "fires a multi-topic listen: handler notified via a MIDDLE topic in its list" do
    # Regression (round 811339, CVi.thanos): handler listen: used to be
    # typed as a single optional string, so a handler listening on
    # several topics at once never matched any bare notify: naming one
    # of them - the run aborted with HandlerNotFoundError instead.
    host = make_host
    handler = make_handler("Restart sidecar service")
    handler.listen = ["restart thanos", "restart thanos-sidecar", "restart thanos bucket"]
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "restart thanos")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "runs a multi-topic listen: handler only ONCE when notified via two of its topics in one flush" do
    # Ansible's own dedup rule: a handler notified through more
    # than one of its listen topics (or the same topic twice) in a
    # single flush still runs exactly once.
    host = make_host
    handler = make_handler("Restart sidecar service")
    handler.listen = ["restart thanos", "restart thanos-sidecar"]
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "restart thanos")
    runner.notify(host, "restart thanos-sidecar")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)

    counter[0].must_equal(1)
  end

  it "runs handlers in definition order, not notification order" do
    host = make_host
    first = make_handler("first")
    second = make_handler("second")
    runner = Krikri::HandlerRunner.new([first, second], [host])
    # Notify in reverse order
    runner.notify(host, "second")
    runner.notify(host, "first")

    order = [] of String
    callback = ->(handler : Krikri::Task, _host : Krikri::Host) {
      order << handler.name
      JSON.parse({"changed" => true, "failed" => false}.to_json)
    }
    runner.run(callback, fresh_results(host), false)

    order.must_equal(["first", "second"])
  end

  it "attaches a notification to the LAST copy of a same-named handler, not the first" do
    # Ansible resolves a flush-time notification by walking the play's
    # handler blocks REVERSED ("last handler loaded with the same name
    # wins") but each block forward, so when a role's handlers exist
    # twice - loaded statically as a dependency and again through a later
    # include_role: - the notification executes the include_role copy, at
    # its position AFTER the dependent role's own handlers. Matching the
    # wrong copy made the notified handler run at that early position:
    # issue #804, 0x0i.geth ran "Reload systemd units" (static dependency
    # copy) before "Restart Geth service" where ansible ran "Restart Geth
    # service" first, then the include_role copy of "Reload systemd
    # units". The listen: rule behaves the same way.
    host = make_host
    static_reload = make_handler("Reload units")
    static_reload.listen = ["reload"]
    restart = make_handler("Restart svc")
    restart.listen = ["restart"]
    dynamic_reload = make_handler("Reload units")
    dynamic_reload.listen = ["reload"]
    # The static dependency's handlers and the include_role:'s are separate
    # handler BLOCKS (their own handler_block_id), which is what makes the
    # later-loaded copy the one ansible runs.
    static_reload.handler_block_id = 1
    restart.handler_block_id = 1
    dynamic_reload.handler_block_id = 2
    runner = Krikri::HandlerRunner.new([static_reload, restart, dynamic_reload], [host])
    runner.notify(host, "restart")
    runner.notify(host, "reload")

    order = [] of Krikri::Task
    callback = ->(handler : Krikri::Task, _host : Krikri::Host) {
      order << handler
      JSON.parse({"changed" => true, "failed" => false}.to_json)
    }
    runner.run(callback, fresh_results(host), false)

    order.must_equal([restart, dynamic_reload])
  end

  it "runs the FIRST same-named handler inside one handler block, not the last" do
    # Regression (issue #1254, mahdi22.postgresql): a role's
    # handlers/main.yml is ONE handler BLOCK for ansible's notification
    # search, and a block is walked forward, so two same-named handlers
    # in it resolve to the FIRST definition. The globally-reversed sweep
    # ran the last (unguarded) copy instead, so the role's `when:`-guarded
    # first "Apt Update" never reported its skipping line, its cache
    # update ran, the postgresql package then appeared installable and
    # the play continued where ansible had failed.
    host = make_host
    guarded = make_handler("Apt Update")
    guarded.listen = ["apt update"]
    unguarded = make_handler("Apt Update")
    unguarded.listen = ["apt update"]
    runner = Krikri::HandlerRunner.new([guarded, unguarded], [host])
    runner.notify(host, "Apt Update")
    runner.notify(host, "apt update")

    ran = [] of Krikri::Task
    callback = ->(handler : Krikri::Task, _host : Krikri::Host) {
      ran << handler
      JSON.parse({"changed" => true, "failed" => false}.to_json)
    }
    runner.run(callback, fresh_results(host), false)

    # Neither the name pass nor the listen pass may attach the later copy.
    ran.must_equal([guarded])
  end

  it "runs an earlier handler, matched by its RENDERED name, in the next flush" do
    # Regression: a handler re-notifying an EARLIER handler by the name
    # that name_resolver renders it to (the entire reason the resolver
    # exists - role handlers' names are frequently templates) used to be
    # matched against the raw `candidate.name` instead, never found its
    # target, and it silently never ran.
    host = make_host
    early = make_handler("Restart {{ svc }}")
    late = make_handler("late")
    late.notify = ["Restart mysvc"]
    runner = Krikri::HandlerRunner.new([early, late], [host])
    runner.notify(host, "late")

    counts = Hash(String, Int32).new(0)
    callback = ->(handler : Krikri::Task, _host : Krikri::Host) {
      counts[handler.name] += 1
      JSON.parse({"changed" => true, "failed" => false}.to_json)
    }
    # Render "{{ svc }}" the way TaskExecutor's real resolver would.
    resolver = ->(task : Krikri::Task, _host : Krikri::Host) {
      task.name.gsub("{{ svc }}", "mysvc")
    }
    runner.run(callback, fresh_results(host), false, resolver)

    # "late" has passed `early` already, which waits for the next flush.
    counts.must_equal({"late" => 1})
    runner.any_notified?.must_equal(true)
    runner.run(callback, fresh_results(host), false, resolver)
    runner.any_notified?.must_equal(false)
    counts["Restart {{ svc }}"].must_equal(1)
    counts["late"].must_equal(1)
  end

  it "matches a notification exactly - bare name or the handler's own role label only (#3501)" do
    # Ansible's search set is {name, get_name(False), get_name(True)}:
    # a wrong qualifier matches nothing, and a bare notify never
    # matches a handler literally named "role : name".
    role_handler = make_handler("restart svc")
    role_handler.role_name = "myrole"
    Krikri::HandlerRunner.name_matches_notification?(role_handler, "restart svc", "restart svc").must_equal(true)
    Krikri::HandlerRunner.name_matches_notification?(role_handler, "restart svc", "myrole : restart svc").must_equal(true)
    Krikri::HandlerRunner.name_matches_notification?(role_handler, "restart svc", "wrong : restart svc").must_equal(false)
    Krikri::HandlerRunner.name_matches_notification?(role_handler, "restart svc", "ns.col.myrole : restart svc").must_equal(false)

    collection_handler = make_handler("restart svc")
    collection_handler.role_name = "ns.col.myrole"
    collection_handler.ansible_collection_name = "ns.col"
    Krikri::HandlerRunner.name_matches_notification?(collection_handler, "restart svc", "ns.col.myrole : restart svc").must_equal(true)
    Krikri::HandlerRunner.name_matches_notification?(collection_handler, "restart svc", "myrole : restart svc").must_equal(true)
    Krikri::HandlerRunner.name_matches_notification?(collection_handler, "restart svc", "col.myrole : restart svc").must_equal(false)

    literal = make_handler("myrole : restart svc")
    Krikri::HandlerRunner.name_matches_notification?(literal, "myrole : restart svc", "myrole : restart svc").must_equal(true)
    Krikri::HandlerRunner.name_matches_notification?(literal, "myrole : restart svc", "restart svc").must_equal(false)

    play_handler = make_handler("restart svc")
    Krikri::HandlerRunner.name_matches_notification?(play_handler, "restart svc", "myrole : restart svc").must_equal(false)
  end

  it "does not run a handler on a wrong-qualifier or qualified-listen notification (#3501)" do
    host = make_host
    role_handler = make_handler("restart svc")
    role_handler.role_name = "myrole"
    role_handler.listen = ["mytopic"]
    runner = Krikri::HandlerRunner.new([role_handler], [host])
    runner.notify(host, "wrong : restart svc")
    runner.notify(host, "qual : mytopic")

    counter = [0]
    runner.run(counting_callback(counter), fresh_results(host), false)
    counter[0].must_equal(0)
  end

  it "stands down recording for a handler_unreachable_counted result" do
    # The executor books an unreachable handler result itself (fatal
    # report, unreachable stat, host halted) before handing it back -
    # the counted marker must keep this recording step from displaying
    # and recounting it as ok.
    host = make_host
    runner = Krikri::HandlerRunner.new([make_handler("restart host")], [host])
    runner.notify(host, "restart host")

    results = fresh_results(host)
    callback = ->(_handler : Krikri::Task, _host : Krikri::Host) {
      JSON.parse({
        "changed"                     => false,
        "handler_unreachable_counted" => true,
      }.to_json)
    }
    runner.run(callback, results, false)

    results[host.name]["ok"].must_equal(0)
    results[host.name]["failed"].must_equal(0)
  end

  it "recounts a handler result when the counted marker is absent" do
    host = make_host
    runner = Krikri::HandlerRunner.new([make_handler("restart host")], [host])
    runner.notify(host, "restart host")

    results = fresh_results(host)
    callback = ->(_handler : Krikri::Task, _host : Krikri::Host) {
      JSON.parse({"changed" => false, "failed" => false}.to_json)
    }
    runner.run(callback, results, false)

    results[host.name]["ok"].must_equal(1)
  end

  it "counts a failed handler caught by ignore_errors: as ok+ignored, not failed" do
    # Issue #1112: the recording step dropped the handler's
    # ignore_errors: entirely (display_result/update_stats got no such
    # value), so the "...ignoring" line ansible prints never appeared
    # and the recap counted failed=1 where ansible counts ok + ignored.
    host = make_host
    handler = make_handler("failing handler")
    handler.ignore_errors_kw.value = true
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "failing handler")

    results = {host.name => {"ok" => 0, "changed" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0, "ignored" => 0}}
    callback = ->(_handler : Krikri::Task, _host : Krikri::Host) {
      JSON.parse({"changed" => false, "failed" => true, "msg" => "handler failed on purpose"}.to_json)
    }
    runner.run(callback, results, false)

    results[host.name]["failed"].must_equal(0)
    results[host.name]["ok"].must_equal(1)
    results[host.name]["ignored"].must_equal(1)
  end

  it "resolves a templated ignore_errors: through the threaded resolver, not the parse-time guess" do
    # Issue #1112's shape: `ignore_errors: "{{ ansible_check_mode }}"`.
    # The parse-time guess defaults templated values to TRUE, which is
    # wrong on a normal (non-check) run where ansible does NOT ignore -
    # only the live resolution threaded in from TaskExecutor can follow
    # the run's real mode, and the recording step must obey it.
    host = make_host
    handler = make_handler("failing handler")
    handler.ignore_errors_kw.expr = "{{ ansible_check_mode }}"
    handler.ignore_errors_kw.value = true
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "failing handler")

    results = {host.name => {"ok" => 0, "changed" => 0, "failed" => 0, "skipped" => 0, "rescued" => 0, "ignored" => 0}}
    callback = ->(_handler : Krikri::Task, _host : Krikri::Host) {
      JSON.parse({"changed" => false, "failed" => true}.to_json)
    }
    # Runtime resolution says FALSE (a normal run): the failure must
    # count failed even though the parse-time guess says ignore.
    resolver = ->(_task : Krikri::Task, _host : Krikri::Host) { false }
    runner.run(callback, results, false, nil, nil, nil, resolver)

    results[host.name]["failed"].must_equal(1)
    results[host.name]["ok"].must_equal(0)
    results[host.name]["ignored"].must_equal(0)
  end

  it "consults the threaded delegate resolver for a recorded handler result" do
    # Issue #1245: a delegated handler's result line carries ansible's
    # `host -> delegate` label. HandlerRunner has no variable context of
    # its own, so TaskExecutor resolves the name and threads it in - the
    # recording step must ask for it, or the label never reaches
    # ResultDisplay.
    host = make_host
    handler = make_handler("delegated handler")
    handler.delegate_to = "helper"
    runner = Krikri::HandlerRunner.new([handler], [host])
    runner.notify(host, "delegated handler")

    seen = [] of String
    callback = ->(_handler : Krikri::Task, _host : Krikri::Host) {
      JSON.parse({"changed" => false, "failed" => false}.to_json)
    }
    resolver = ->(task : Krikri::Task, _host : Krikri::Host) : String? {
      seen << task.delegate_to.to_s
      "helper"
    }
    runner.run(callback, fresh_results(host), false, nil, nil, nil, nil, resolver)

    seen.must_equal(["helper"])
  end
end
