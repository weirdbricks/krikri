require "../minitest_helper"
require "../../scripts/audit_ledger"

# Integrity guard for the committed audit coverage ledger: it must describe
# exactly the in-scope tree, with well-formed columns and a recorded hash on
# every row that claims an audit result. Drift detection (hash vs current
# content) is bin/audit_ledger --check's gate; this spec stays offline and
# only checks the ledger's shape and membership.
describe "audit ledger" do
  it "has exactly one well-formed row per in-scope unit" do
    root = AuditLedger.resolve_root
    problems = AuditLedger.integrity_problems(root)
    problems.must_equal([] of String, "audit_ledger.tsv is out of sync with the tree:\n#{problems.join("\n")}")
  end

  it "rejects malformed ledger lines" do
    rows, errors = AuditLedger.parse_ledger("plugins/apt.cr\tplugin\tmodule:apt\taudited\n")
    rows.size.must_equal(0)
    errors.size.must_equal(1)
  end

  it "syncs, marks, demotes drift, and removes vanished paths" do
    root = File.join(Dir.tempdir, "krikri-audit-ledger-#{Process.pid}-#{Random.rand(1_000_000_000)}")
    FileUtils.mkdir_p(File.join(root, "plugins"))
    plugin = File.join(root, "plugins", "a.cr")
    File.write(plugin, "one\n")
    sink = IO::Memory.new
    begin
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      rows, errors = AuditLedger.read_ledger(root)
      errors.must_equal([] of String)
      rows.size.must_equal(1)
      rows[0].path.must_equal("plugins/a.cr")
      rows[0].status.must_equal("pending")

      AuditLedger.cmd_mark(root, "plugins/a.cr", "audited", "#12, #7,,", "clean", io: sink).must_equal(0)
      rows, _ = AuditLedger.read_ledger(root)
      rows[0].status.must_equal("audited")
      rows[0].issues.must_equal("#12,#7")
      rows[0].hash.matches?(/\A[0-9a-f]{64}\z/).must_equal(true)

      File.write(plugin, "two\n")
      AuditLedger.check_problems(root).empty?.must_equal(false)
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      rows, _ = AuditLedger.read_ledger(root)
      rows[0].status.must_equal("stale")
      AuditLedger.check_problems(root).must_equal([] of String)

      File.delete(plugin)
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      rows, _ = AuditLedger.read_ledger(root)
      rows.size.must_equal(0)
      AuditLedger.integrity_problems(root).must_equal([] of String)
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "leaves the ledger file untouched when a sync changes nothing" do
    root = File.join(Dir.tempdir, "krikri-audit-ledger-#{Process.pid}-#{Random.rand(1_000_000_000)}")
    FileUtils.mkdir_p(File.join(root, "plugins"))
    File.write(File.join(root, "plugins", "a.cr"), "one\n")
    sink = IO::Memory.new
    begin
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      path = AuditLedger.ledger_path(root)
      old = Time.utc(2000, 1, 1)
      File.utime(old, old, path)
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      File.info(path).modification_time.must_equal(old)
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "keys live cases rows by issue across row insertion" do
    root = File.join(Dir.tempdir, "krikri-audit-ledger-#{Process.pid}-#{Random.rand(1_000_000_000)}")
    live_dir = File.join(root, "test", "fixtures", "divergence", "live")
    FileUtils.mkdir_p(live_dir)
    cases = File.join(live_dir, "cases.txt")
    File.write(cases, "# issue\trole\twhy\n1\trole_a\twhy\n2\trole_b\twhy\n")
    sink = IO::Memory.new
    begin
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      rows, _ = AuditLedger.read_ledger(root)
      rows.map(&.path).must_equal([
        "test/fixtures/divergence/live/cases.txt#1",
        "test/fixtures/divergence/live/cases.txt#2",
      ])
      AuditLedger.cmd_mark(root, rows[0].path, "audited", nil, "clean", io: sink).must_equal(0)

      File.write(cases, "# issue\trole\twhy\n3\trole_c\twhy\n1\trole_a\twhy\n2\trole_b\twhy\n")
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      rows, _ = AuditLedger.read_ledger(root)
      rows.map(&.path).must_equal([
        "test/fixtures/divergence/live/cases.txt#1",
        "test/fixtures/divergence/live/cases.txt#2",
        "test/fixtures/divergence/live/cases.txt#3",
      ])
      rows[0].status.must_equal("audited")
      AuditLedger.check_problems(root).must_equal([] of String)
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "builds the audit subcommand's crush invocation" do
    args = AuditLedger.audit_args("/repo", 5, "plugin", nil, nil)
    args[0, 8].must_equal(["run", "--yolo", "--cwd", "/repo", "--model", "neuralwatt/deepseek-v4.1-flash-flex", "--reasoning-effort", "medium"])
    args.last.includes?("audit-sweep").must_equal(true)
    args.last.includes?("--next 5 --kind plugin").must_equal(true)
    with_model = AuditLedger.audit_args("/repo", 5, nil, "m", "/tmp/audit.log")
    with_model[4, 2].must_equal(["--model", "m"])
    with_model[8, 2].must_equal(["--log-file", "/tmp/audit.log"])
  end

  it "reports the audit log path" do
    AuditLedger.audit_log_path("/repo", nil).must_equal("/repo/.crush/logs/crush.log")
    AuditLedger.audit_log_path("/repo", "/tmp/a.log").must_equal("/tmp/a.log")
  end

  it "derives a per-unit default audit log file" do
    root = File.join(Dir.tempdir, "krikri-audit-ledger-#{Process.pid}-#{Random.rand(1_000_000_000)}")
    begin
      picked = [AuditLedger::Row.new("src/krikri/shell.cr", "engine", "-", "pending")]
      path = AuditLedger.default_audit_log_file(root, picked)
      path.must_equal(File.join(root, ".crush", "logs", "audit", "src", "krikri", "shell.cr.log"))
      File.directory?(File.dirname(path)).must_equal(true)
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "collects issue numbers from the ledger" do
    root = File.join(Dir.tempdir, "krikri-audit-ledger-#{Process.pid}-#{Random.rand(1_000_000_000)}")
    FileUtils.mkdir_p(File.join(root, "plugins"))
    File.write(File.join(root, "plugins", "a.cr"), "one\n")
    sink = IO::Memory.new
    begin
      AuditLedger.cmd_sync(root, io: sink).must_equal(0)
      AuditLedger.cmd_mark(root, "plugins/a.cr", "findings", "#12, #7,,", "note", io: sink).must_equal(0)
      AuditLedger.ledger_issue_set(root).to_a.sort.must_equal(["#12", "#7"])
    ensure
      FileUtils.rm_rf(root)
    end
  end
end
