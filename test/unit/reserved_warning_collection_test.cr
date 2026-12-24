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
    store = [] of String
    mutex = Mutex.new
    (Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT + 100).times do |i|
      Krikri::PlaybookParser::WarningCollector.dedup_add?(store, mutex, "warning-#{i}")
    end
    store.size.must_equal(Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT)
    refute(store.includes?("warning-0"))
    (Krikri::PlaybookParser.reserved_dedup_size <= 3 * Krikri::PlaybookParser::WarningCollector::RESERVED_DEDUP_LIMIT).must_equal(true)
  end
end
