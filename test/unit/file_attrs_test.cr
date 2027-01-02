require "../minitest_helper"
require "../../src/krikri/plugin_helpers/file_attrs"

# basic.py's two file-common setters do NOT report a refused syscall the same
# way: set_owner_if_different calls
# `fail_json(path=..., msg='chown failed', exception=ex)` while
# set_group_if_different calls `fail_json(msg='chgrp failed')` and drops the
# OSError entirely. Every krikri emitter of those two messages reads them from
# here (issue #2343, elan.monitoring_promtail's `group: adm recurse: true` on
# /var/log), so the asymmetry below is the single place it can regress.

# A real File::Error carrying a real errno text, whatever the running user's
# privileges: ENOENT needs no privilege at all.
private def file_attrs_spec_error : File::Error
  File.info("/no/such/path/or/daemon")
  raise "expected File.info to raise"
rescue ex : File::Error
  ex
end

describe Krikri::PluginHelpers::FileAttrs do
  it "words a refused chgrp without the OSError and a refused chown with it" do
    error = file_attrs_spec_error
    path = "/no/such/path/or/daemon"

    Krikri::PluginHelpers::FileAttrs.syscall_msg(Krikri::PluginHelpers::FileAttrs::Attr::Owner).must_equal("chown failed")
    Krikri::PluginHelpers::FileAttrs.syscall_msg(Krikri::PluginHelpers::FileAttrs::Attr::Group).must_equal("chgrp failed")

    Krikri::PluginHelpers::FileAttrs.syscall_exception(Krikri::PluginHelpers::FileAttrs::Attr::Group, path, error).must_be_nil
    Krikri::PluginHelpers::FileAttrs.syscall_exception(Krikri::PluginHelpers::FileAttrs::Attr::Owner, path, error).must_equal(
      "[Errno 2] No such file or directory: b'#{path}'")

    # The finished-string form keeps the msg as the block's first segment.
    Krikri::PluginHelpers::FileAttrs.syscall_block_text(Krikri::PluginHelpers::FileAttrs::Attr::Group, path, error).must_equal("chgrp failed")
    Krikri::PluginHelpers::FileAttrs.syscall_block_text(Krikri::PluginHelpers::FileAttrs::Attr::Owner, path, error).must_equal(
      "chown failed: [Errno 2] No such file or directory: b'#{path}'")
  end

  it "escapes the OSError filename with CPython's bytes repr" do
    error = file_attrs_spec_error
    path = "/tmp/a'b\\c"

    # CPython switches to double quotes when the path has a single quote
    # and no double quote, and still escapes the backslash.
    Krikri::PluginHelpers::FileAttrs.syscall_exception(Krikri::PluginHelpers::FileAttrs::Attr::Owner, path, error).must_equal(
      %([Errno 2] No such file or directory: b"/tmp/a'b\\\\c"))
    Krikri::PluginHelpers::FileAttrs.syscall_block_text(Krikri::PluginHelpers::FileAttrs::Attr::Owner, path, error).must_equal(
      %(chown failed: [Errno 2] No such file or directory: b"/tmp/a'b\\\\c"))

    # The errno-only overload (chmod crash, touch, mode) renders the same repr.
    Krikri::PluginHelpers::FileAttrs.os_error_text(Errno::ENOENT.value, "/tmp/a'b\\c").must_equal(
      %([Errno 2] No such file or directory: b"/tmp/a'b\\\\c"))
    Krikri::PluginHelpers::FileAttrs.os_error_text(Errno::ENOENT.value, "/tmp/a'b\"c").must_equal(
      "[Errno 2] No such file or directory: b'/tmp/a\\'b\"c'")
  end

  it "words an unresolvable owner/group name the way basic.py does" do
    Krikri::PluginHelpers::FileAttrs.lookup_msg(Krikri::PluginHelpers::FileAttrs::Attr::Owner, "deploy")
      .must_equal("chown failed: failed to look up user deploy")
    Krikri::PluginHelpers::FileAttrs.lookup_msg(Krikri::PluginHelpers::FileAttrs::Attr::Group, "deploy")
      .must_equal("chgrp failed: failed to look up group deploy")
    # An explicit empty name keeps its trailing space, like real's %s.
    Krikri::PluginHelpers::FileAttrs.lookup_msg(Krikri::PluginHelpers::FileAttrs::Attr::Group, "")
      .must_equal("chgrp failed: failed to look up group ")
  end

  it "recognises a rendered syscall failure with or without the executor's brief" do
    {
      "chown failed",
      "chown failed: [Errno 1] Operation not permitted: b'/var/log'",
      "chgrp failed",
      "Task failed: Module failed: chgrp failed",
    }.each do |msg|
      Krikri::PluginHelpers::FileAttrs.syscall_failure?(msg).must_equal(true, msg)
    end
    Krikri::PluginHelpers::FileAttrs.syscall_failure?("chown failed: failed to look up user deploy").must_equal(true)
    Krikri::PluginHelpers::FileAttrs.syscall_failure?("Failed to find handler for \"x\"").must_equal(false)
    Krikri::PluginHelpers::FileAttrs.syscall_failure?("chmod failed").must_equal(false)
  end

  it "recognises a rendered lookup failure and extracts the name it names" do
    Krikri::PluginHelpers::FileAttrs.lookup_failure_name("chgrp failed: failed to look up group wheel").must_equal("wheel")
    Krikri::PluginHelpers::FileAttrs.lookup_failure_name("Task failed: Module failed: chown failed: failed to look up user crystal_ansible_spec_nonexistent_user")
      .must_equal("crystal_ansible_spec_nonexistent_user")
    Krikri::PluginHelpers::FileAttrs.lookup_failure?("chgrp failed").must_equal(false)
    Krikri::PluginHelpers::FileAttrs.lookup_failure_name("chown failed").must_be_nil
  end

  it "accepts symbolic clauses with no explicit user list" do
    # Real basic.py splits on the operator without dropping the empty leading
    # section, so "+x"/"-w"/"=rw" mean the implicit all-users scope.
    {"+x", "-w", "=rw", "+rwX", "u+x", "a+x", "g=u", ",+x"}.each do |mode|
      Krikri::PluginHelpers::FileAttrs.invalid_symbolic_clause(mode).must_be_nil(mode)
    end
    Krikri::PluginHelpers::FileAttrs.invalid_symbolic_clause("x+r").must_equal("x+r")
    Krikri::PluginHelpers::FileAttrs.invalid_symbolic_clause("+z").must_equal("+z")
    Krikri::PluginHelpers::FileAttrs.invalid_symbolic_clause("u+x,w+x")
      .must_equal("w+x")
  end

  it "parses modes with Python's int(mode, 8) grammar" do
    {
      "0644"    => 0o644,
      "644"     => 0o644,
      "0o644"   => 0o644,
      "0O644"   => 0o644,
      "0000644" => 0o644,
      "644 "    => 0o644,
      " 644"    => 0o644,
      "6_4"     => 0o64,
      "0o_644"  => 0o644,
      "77777"   => 0o77777,
      "0"       => 0,
      "-755"    => -0o755,
      "-0"      => 0,
      "+644"    => 0o644,
    }.each do |text, expected|
      Krikri::PluginHelpers::FileAttrs.parse_mode(text).must_equal(expected, text)
    end
    ["", "   ", "0o", "8", "u+x", "644_", "_644", "6__4"].each do |text|
      Krikri::PluginHelpers::FileAttrs.parse_mode(text).must_be_nil(text)
    end
  end

  it "parses owner/group ids the way basic.py's int() does before name lookups" do
    {
      "5"   => 5,
      "05"  => 5,
      " 7 " => 7,
      "+7"  => 7,
      "-1"  => -1,
      "1_0" => 10,
      "0_5" => 5,
    }.each do |text, expected|
      Krikri::PluginHelpers::FileAttrs.python_int(text).must_equal(expected, text)
    end
    {
      ""             => nil,
      "  "           => nil,
      "+"            => nil,
      "_5"           => nil,
      "5_"           => nil,
      "1__0"         => nil,
      "0x10"         => nil,
      "no-such-user" => nil,
    }.each do |text, expected|
      Krikri::PluginHelpers::FileAttrs.python_int(text).must_equal(expected, text)
    end
  end

  it "accepts Unicode decimal digits and whitespace like CPython int()" do
    {
      "١٢"            => 12,
      "１２"            => 12,
      "१२"            => 12,
      "+١_٢"          => 12,
      "-١٢"           => -12,
      "\u00a01\u00a0" => 1,
    }.each do |text, expected|
      Krikri::PluginHelpers::FileAttrs.python_int(text).must_equal(expected, text)
    end
    # Category No numerics and U+001C separators are not int() input.
    {"²", "\u001c1\u001c"}.each do |text|
      Krikri::PluginHelpers::FileAttrs.python_int(text).must_be_nil(text)
    end
  end

  it "keeps owner/group ids above Int32 instead of overflowing" do
    {
      "4000000000"    => 4000000000_i64,
      "4294967295"    => 4294967295_i64,
      "+4000000000"   => 4000000000_i64,
      "4_000_000_000" => 4000000000_i64,
    }.each do |text, expected|
      Krikri::PluginHelpers::FileAttrs.python_int(text).must_equal(expected, text)
    end
  end
end
