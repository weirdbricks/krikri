require "../minitest_helper"
require "../../src/krikri/unsafe_values"
require "c/unistd"

lib LibC
  fun dup(oldfd : Int32) : Int32
end

# Test-only override of UnsafeValues.register_tagged: byte-for-byte the
# real recorder except that a tagged scalar whose text is the sentinel
# RECORDS itself first and then raises a non-parse exception, aborting
# the walk mid-document. This is the stubbed trigger for the "parseable
# document, walk blows up partway" case - real YAML cannot produce it
# (Crystal's pull parser caps nesting at 513 with a YAML::ParseException,
# and unknown aliases also raise YAML::ParseException), so no genuine
# input can be used.
module Krikri
  module UnsafeValues
    private def self.register_tagged(value : String, keys : Array(String)) : Nil
      @@texts.add(value)
      owners = @@tagged_owners[value] ||= Set(String).new
      keys.each { |key| owners.add(key) }
      raise Exception.new("simulated mid-walk failure") if value == "MARKED_BEFORE_FAILURE"
    end
  end
end

def capture_stderr(&)
  saved_fd = LibC.dup(STDERR.fd)
  err_file = File.tempfile("krikri-spec-stderr")
  STDERR.reopen(err_file)
  begin
    yield
    err_file.rewind
    err_file.gets_to_end
  ensure
    if saved_fd >= 0
      # Close through the wrapper, never LibC.close: a wrapper whose fd was
      # closed behind its back still closes that fd NUMBER from its GC
      # finalizer later - by then reused by some other test's pipe/file
      # (EBADF on close, dup2 failures in Process.new children).
      saved = IO::FileDescriptor.new(saved_fd)
      STDERR.reopen(saved)
      saved.close
    end
    err_file.try(&.close)
  end
end

describe Krikri::UnsafeValues do
  describe ".mark_yaml_text" do
    it "degrades to a partial walk with a warning when a parseable document fails mid-walk" do
      doc = %(key1: !unsafe "MARKED_BEFORE_FAILURE"\nkey2: !unsafe "MARKED_AFTER_FAILURE"\n)

      stderr = capture_stderr do
        Krikri::UnsafeValues.mark_yaml_text(doc)
      end

      Krikri::UnsafeValues.unsafe_text?("MARKED_BEFORE_FAILURE").must_equal(true)
      Krikri::UnsafeValues.unsafe_text?("MARKED_AFTER_FAILURE").must_equal(false)
      stderr.must_include("!unsafe pre-scan aborted mid-document")
      stderr.must_include("simulated mid-walk failure")
      stderr.must_include("key1: !unsafe")
    end

    it "still records !unsafe scalars in a document whose walk succeeds" do
      doc = %(a: !unsafe "plain-walk-success-sentinel"\nb: ok\n)

      Krikri::UnsafeValues.mark_yaml_text(doc)

      Krikri::UnsafeValues.unsafe_text?("plain-walk-success-sentinel").must_equal(true)
      Krikri::UnsafeValues.unsafe_text?("ok").must_equal(false)
    end

    it "stays silent for a malformed document (the real parse reports it)" do
      doc = %(a: !unsafe "broken\n  b: [unclosed\n)

      stderr = capture_stderr do
        Krikri::UnsafeValues.mark_yaml_text(doc)
      end

      stderr.must_be_empty
    end
  end

  describe ".unsafe_for?" do
    # Issue #2918: ansible-core taints the one object the `!unsafe` tag
    # constructed, so an untagged variable that merely spells the same
    # text is still its own template and must render - while the tagged
    # one stays verbatim.
    it "keeps a tagged text verbatim only for the binding it was declared under" do
      doc = %(raw_secret_2918: !unsafe "{{ vault_token_2918 }}"\nplain_2918: "{{ vault_token_2918 }}"\n)
      Krikri::UnsafeValues.mark_yaml_text(doc)
      text = "{{ vault_token_2918 }}"

      Krikri::UnsafeValues.unsafe_for?("raw_secret_2918", text).must_equal(true)
      Krikri::UnsafeValues.unsafe_for?("plain_2918", text).must_equal(false)
      # A gate with no binding in hand cannot rule out one: conservative.
      Krikri::UnsafeValues.unsafe_for?(nil, text).must_equal(true)
    end

    it "keeps a tagged text verbatim under a name it was copied to" do
      doc = %(raw_2971: !unsafe "{{ secret_2971 }}"\n)
      Krikri::UnsafeValues.mark_yaml_text(doc)

      Krikri::UnsafeValues.unsafe_for?("item", "{{ secret_2971 }}").must_equal(true)
    end

    # Hostile execution data has no author binding - the text IS the
    # taint, wherever and under whichever name it surfaces.
    it "keeps execution-result text verbatim for every binding" do
      hostile = "{{ lookup('pipe', 'touch /tmp/unsafe-for-2918') }}"
      Krikri::UnsafeValues.mark_value(JSON::Any.new(hostile))

      Krikri::UnsafeValues.unsafe_for?("any_name_2918", hostile).must_equal(true)
      Krikri::UnsafeValues.unsafe_for?(nil, hostile).must_equal(true)
    end

    it "binds a tagged file's texts to the root include_vars name: wraps them under" do
      doc = %(db_2918:\n  pass_2918: !unsafe "{{ db_password_2918 }}"\n)
      Krikri::UnsafeValues.mark_yaml_text(doc)
      text = "{{ db_password_2918 }}"
      loaded = JSON.parse(%({"db_2918": {"pass_2918": #{text.to_json}}}))

      # A name the document never spelled holds the value all the same (#2971).
      Krikri::UnsafeValues.unsafe_for?("os_vars_2918", text).must_equal(true)
      Krikri::UnsafeValues.alias_binding("os_vars_2918", loaded)
      Krikri::UnsafeValues.unsafe_for?("os_vars_2918", text).must_equal(true)
    end
  end

  describe ".tagged_string_under?" do
    it "matches only an !unsafe string written under the clause's own key" do
      doc = %(when: !unsafe "{{ qv_2949 }}"\nnative_2949: !unsafe "true"\nplain_2949: "{{ qv_2949 }}"\n)
      Krikri::UnsafeValues.mark_yaml_text(doc)

      Krikri::UnsafeValues.tagged_string_under?("when", "{{ qv_2949 }}").must_equal(true)
      Krikri::UnsafeValues.tagged_string_under?("until", "{{ qv_2949 }}").must_equal(false)
      Krikri::UnsafeValues.tagged_string_under?("native_2949", "true").must_equal(false)
    end

    it "leaves a clause text the author also wrote untagged to evaluate" do
      doc = %(- when: !unsafe "both_2949"\n- when:\n    - both_2949\n- when: [!unsafe "only_2949"]\n  msg: only_2949\n)
      Krikri::UnsafeValues.mark_yaml_text(doc)

      Krikri::UnsafeValues.tagged_string_under?("when", "both_2949").must_equal(false)
      Krikri::UnsafeValues.tagged_string_under?("when", "only_2949").must_equal(true)
    end
  end
end
