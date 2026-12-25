require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "file_utils"

# Issue #3288: load-time warning state is owned by one WarningCollector
# per fiber parse scope, so a notice from a refused parse never leaks
# into the next parse, concurrent fibers never share a buffer, and the
# run-wide dedup stores stay bounded over many parses in one process.
describe "reserved warning collection lifecycle" do
  it "drops a static import notice from a refused parse instead of leaking it into the next parse" do
    dir = PluginSpecHelper.tmp_path("reserved-collection-leak")
    FileUtils.mkdir_p(dir)
    inner = File.join(dir, "inner.yml")
    File.write(inner, "- debug: msg=inner\n")
    refused = File.join(dir, "refused.yml")
    File.write(refused, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_tasks: inner.yml
          - include: gone.yml
      YAML
    begin
      Krikri::PlaybookParser.parse(refused)
      raise "expected the refused parse to raise"
    rescue
    end
    clean = File.join(dir, "clean.yml")
    File.write(clean, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - debug: msg=hi
      YAML
    Krikri::PlaybookParser.parse(clean)
    refute(Krikri::PlaybookParser.drain_static_import_notices.join("\n").includes?(inner))
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "keeps notices apart for two fibers parsing at the same time" do
    recorded_a = Channel(String).new(1)
    recorded_b = Channel(String).new(1)
    go = Channel(Nil).new(2)
    result_a = Channel(String).new(1)
    result_b = Channel(String).new(1)
    spawn do
      Krikri::PlaybookParser.record_static_import("/tmp/a-inner.yml")
      recorded_a.send("recorded")
      go.receive
      result_a.send(Krikri::PlaybookParser.drain_static_import_notices.join("\n"))
    end
    spawn do
      Krikri::PlaybookParser.record_static_import("/tmp/b-inner.yml")
      recorded_b.send("recorded")
      go.receive
      result_b.send(Krikri::PlaybookParser.drain_static_import_notices.join("\n"))
    end
    recorded_a.receive.must_equal("recorded")
    recorded_b.receive.must_equal("recorded")
    go.send(nil)
    go.send(nil)
    result_a.receive.must_equal("statically imported: /tmp/a-inner.yml")
    result_b.receive.must_equal("statically imported: /tmp/b-inner.yml")
    Krikri::PlaybookParser.drain_static_import_notices.must_be_empty
  end

  it "bounds the run-wide dedup stores over many parses" do
    store = Set(String).new
    mutex = Mutex.new
    (Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT + 100).times do |i|
      Krikri::PlaybookParser::WarningCollector.dedup_add?(store, mutex, "warning-#{i}")
    end
    store.size.must_equal(Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT)
    refute(store.includes?("warning-0"))
    (Krikri::PlaybookParser.reserved_dedup_size <= 3 * Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT).must_equal(true)
  end

  it "leaves no collector behind after many spawned fibers parse a file with a static import" do
    dir = PluginSpecHelper.tmp_path("reserved-collection-fibers")
    FileUtils.mkdir_p(dir)
    inner = File.join(dir, "inner.yml")
    File.write(inner, "- debug: msg=inner\n")
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - import_tasks: inner.yml
      YAML
    done = Channel(String).new(32)
    baseline = Krikri::PlaybookParser.warning_collector_count
    24.times do |i|
      spawn do
        begin
          Krikri::PlaybookParser.parse(playbook)
          done.send("ok-#{i}")
        rescue ex
          done.send("error-#{i}: #{ex.message}")
        end
      end
    end
    received = [] of String
    24.times do
      select
      when value = done.receive
        received << value
      when timeout(30.seconds)
        raise "timed out waiting for a spawned parse to finish"
      end
    end
    received.each { |value| value.starts_with?("ok-").must_equal(true) }
    # Other tests run on sibling fibers, so allow the count to settle
    # rather than demanding an instant snapshot.
    settled = false
    500.times do
      if Krikri::PlaybookParser.warning_collector_count <= baseline
        settled = true
        break
      end
      sleep(10.milliseconds)
    end
    settled.must_equal(true)
    refute(Krikri::PlaybookParser.drain_static_import_notices.join("\n").includes?(inner))
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "creates no collector for a read outside any parse scope" do
    before = Krikri::PlaybookParser.warning_collector_count
    Krikri::PlaybookParser.current_warning_collector.must_be_nil
    Krikri::PlaybookParser.drain_static_import_notices.must_be_empty
    Krikri::PlaybookParser.warning_collector_count.must_equal(before)
  end

  it "stays silent for a vars file it cannot read as YAML" do
    dir = PluginSpecHelper.tmp_path("reserved-toplevel-unreadable")
    FileUtils.mkdir_p(dir)
    invalid = File.join(dir, "invalid.yml")
    File.write(invalid, Bytes[0x61, 0x3a, 0x20, 0xff, 0xfe, 0x0a])
    vault = File.join(dir, "vault.yml")
    File.write(vault, "$ANSIBLE_VAULT;1.1;AES256\n6530deadbeef\n")
    unreadable = File.join(dir, "unreadable.yml")
    File.write(unreadable, "handlers: []\n")
    File.chmod(unreadable, 0o000)
    Krikri::PlaybookParser.warn_reserved_toplevel_vars_file(invalid)
    Krikri::PlaybookParser.warn_reserved_toplevel_vars_file(vault)
    Krikri::PlaybookParser.warn_reserved_toplevel_vars_file(unreadable)
    Krikri::PlaybookParser.warn_reserved_toplevel_vars_file(dir)
  ensure
    File.chmod(unreadable, 0o644) if unreadable
    FileUtils.rm_rf(dir) if dir
  end
end
