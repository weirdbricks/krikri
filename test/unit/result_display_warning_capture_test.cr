require "../minitest_helper"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/run_options"
require "../../src/krikri/task_executor/result_display"
require "../../src/krikri/variable_substitutor"
require "file_utils"
require "c/unistd"

lib LibC
  fun dup(oldfd : Int32) : Int32
end

# Like unsafe_values_test.cr's capture_stderr, uniquely named so both can
# coexist in the generated suite entrypoint.
private def capture_stderr_fd(&)
  saved_fd = LibC.dup(STDERR.fd)
  err_file = File.tempfile("krikri-capture-stderr")
  STDERR.reopen(err_file)
  begin
    value = yield
    err_file.rewind
    {value, err_file.gets_to_end}
  ensure
    if saved_fd >= 0
      saved = IO::FileDescriptor.new(saved_fd)
      STDERR.reopen(saved)
      saved.close
    end
    err_file.try(&.close)
  end
end

# Issue #489: batch-build prepares every group member up front, so a later
# member's jinja-constant warning fired during batch-build - ahead of
# earlier members' output and even for a task an earlier member's failure
# keeps the play from ever reaching. ResultDisplay.capture_stderr_warnings
# is the capture primitive both warning emitters route through; these tests
# pin its contract: captured text is returned and STDERR stays silent, the
# uncaptured path still writes STDERR, nesting keeps each capture's own
# text, and the jinja-constant block is captured like any other warning.
describe Krikri::ResultDisplay do
  serial! # capture_stderr_fd mutates process-global state (STDERR itself)

  describe ".capture_stderr_warnings" do
    it "returns the warning text and leaves STDERR silent while active" do
      captured, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.capture_stderr_warnings do
          Krikri::ResultDisplay.emit_display_warning("capture-test multi-line\nbody line")
        end
      end

      captured.must_include("[WARNING]: capture-test multi-line")
      captured.must_include("body line")
      # Ansible's format_event ends a multi-line warning with a blank line -
      # the capture must carry it exactly as the uncaptured write would.
      captured.ends_with?("body line\n\n").must_equal(true)
      stderr.must_be_empty
    end

    it "still writes STDERR when no capture is active" do
      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.emit_display_warning("uncaptured-test warning")
      end

      stderr.must_include("[WARNING]: uncaptured-test warning")
    end

    it "gives a nested capture only its own text" do
      inner_text = ""
      outer_text = ""
      _, stderr = capture_stderr_fd do
        outer_text = Krikri::ResultDisplay.capture_stderr_warnings do
          Krikri::ResultDisplay.emit_display_warning("outer-nested warning")
          inner_text = Krikri::ResultDisplay.capture_stderr_warnings do
            Krikri::ResultDisplay.emit_display_warning("inner-nested warning")
          end
        end
      end

      inner_text.must_include("inner-nested warning")
      inner_text.wont_include("outer-nested warning")
      outer_text.must_include("outer-nested warning")
      outer_text.wont_include("inner-nested warning")
      stderr.must_be_empty
    end

    it "captures the jinja-constant embedded-template warning block" do
      src_dir = File.tempname("jinja-const-capture")
      Dir.mkdir_p(src_dir)
      pb_path = File.join(src_dir, "pb.yml")
      File.write(pb_path, <<-YAML)
        ---
        - hosts: localhost
          gather_facts: false
          tasks:
            - authorized_key:
                user: root
                key: "{{ lookup('file', '{{ local_public_key }}') }}"
        YAML
      key_line = File.read_lines(pb_path).index! { |line| line.strip.starts_with?("key:") } + 1

      captured, stderr = capture_stderr_fd do
        Krikri::VarSubstitutor.set_current_task_param(pb_path, key_line, "key")
        begin
          Krikri::ResultDisplay.capture_stderr_warnings do
            Krikri::VariableSubstitutor::ExpressionEvaluator.emit_jinja_const_template_warning
          end
        ensure
          Krikri::VarSubstitutor.pop_current_task_param
        end
      end

      captured.must_include("[WARNING]: Jinja constant strings should not contain embedded templates")
      captured.must_include("Origin: #{pb_path}:")
      captured.must_include("Use inline expressions")
      stderr.must_be_empty
    ensure
      FileUtils.rm_rf(src_dir) if src_dir
    end
  end

  # Issue #979: the same up-front batch-build work also RAISES
  # deprecations - a later member's `when:` reading a top-level fact
  # alias, or its template: rendering a file that does - and those used to
  # write straight to STDERR, so they surfaced for members a failed
  # neighbour keeps the play from ever reaching. A deprecation block is now
  # held back like any other captured output, and - unlike a warning,
  # whose emitter dedupes as it formats - its per-Origin dedupe claim is
  # only spent when the block is actually replayed, so a dropped capture
  # cannot silence the read that really happens.
  describe ".capture_stderr" do
    it "holds a deprecation block back and keeps STDERR silent" do
      origin = "Origin: capture-test-held-#{Random::Secure.hex(4)}.j2"
      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.capture_stderr do
          Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
        end
      end

      stderr.must_be_empty
    end

    it "prints a held-back block once when it is replayed, deduped per origin" do
      origin = "Origin: capture-test-replay-#{Random::Secure.hex(4)}.j2"
      held = Krikri::ResultDisplay.capture_stderr do
        Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
      end

      _, stderr = capture_stderr_fd do
        held.emit
        held.emit
      end

      stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
      stderr.must_include(origin)
      stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
      stderr.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    end

    it "leaves a dropped capture's origin free for the read that really happens" do
      origin = "Origin: capture-test-dropped-#{Random::Secure.hex(4)}.j2"
      _, stderr = capture_stderr_fd do
        # A batch member the play never reached: prepared, then dropped
        # without ever being replayed.
        Krikri::ResultDisplay.capture_stderr do
          Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
        end
        Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
      end

      stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS")
      stderr.must_include(origin)
    end

    it "holds the play_hosts read deprecation back the same way" do
      origin = "Origin: capture-test-play-hosts-#{Random::Secure.hex(4)}.yml"
      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.capture_stderr do
          Krikri::ResultDisplay.emit_play_hosts_deprecation(origin)
        end
      end

      stderr.must_be_empty
    end
  end

  # Issue #2451: both shapes of the same deprecation - a read placed on a
  # value token, and one ansible could not place at all - used to be built by
  # two functions that each spelled out the block body, so a call site could
  # (and the skipped-block label render did) arrive at only one of them.
  # They are one emitter now; these two tests pin each shape's own wording
  # through it.
  describe ".emit_top_level_fact_deprecation (both shapes of one block)" do
    it "prints a placed read's block without any While-processing headline" do
      origin = "Origin: capture-test-placed-#{Random::Secure.hex(4)}.yml"
      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
      end

      stderr.must_include("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS default to `True` is deprecated")
      stderr.must_include(origin)
      stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
      stderr.includes?("While processing").must_equal(false)
    end

    it "prints the unplaced read's block with the untagged headline and excerpt" do
      name = "capture-test-unplaced-#{Random::Secure.hex(4)}"
      origin = "Origin: <unknown>\n\n#{name}\n"
      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.emit_unplaced_top_level_fact_deprecation(name)
      end

      stderr.must_include("[DEPRECATION WARNING]: While processing '#{name}': INJECT_FACTS_AS_VARS")
      stderr.must_include(origin)
      stderr.must_include("This feature will be removed from ansible-core version 2.24.")
      stderr.must_include("Use `ansible_facts[\"fact_name\"]` (no `ansible_` prefix) instead.")
    end
  end

  # Issue #1631: ansible-core 2.21's callback displays a task result's
  # warnings before its deprecations (_handle_warnings), whatever order the
  # module recorded them in. Live-verified vs 2.21.6 + ansible.posix 2.1.0:
  # firewalld_info's ignored-zone [WARNING] prints ahead of BOTH its
  # to_native import deprecation and the exit_json `warnings` one, even
  # though _return_formatted records the exit_json deprecation before it
  # calls warn(). The `_ansible_core_deprecations` marker is the console
  # text of those result deprecations, so it has to follow the warnings.
  describe ".display_result" do
    it "prints a result's [WARNING] before its core [DEPRECATION WARNING] lines" do
      zone_note = "capture-test-zone-#{Random::Secure.hex(4)} have been ignored"
      import_text = "capture-test-import-#{Random::Secure.hex(4)} deprecation"
      exit_json_text = "capture-test-exit-json-#{Random::Secure.hex(4)} deprecation"
      result = JSON.parse({
        "changed"                    => false,
        "warnings"                   => [zone_note],
        "_ansible_core_deprecations" => [import_text, exit_json_text],
      }.to_json)

      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.display_result(Krikri::Host.new("localhost"), result, false)
      end

      warning_at = stderr.index!("[WARNING]: #{zone_note}")
      import_at = stderr.index!("[DEPRECATION WARNING]: #{import_text}")
      exit_json_at = stderr.index!("[DEPRECATION WARNING]: #{exit_json_text}")
      (warning_at < import_at).must_equal(true)
      (import_at < exit_json_at).must_equal(true)
    end
  end

  # Issue #2526: a module result the MODULE itself reported as skipped (a
  # check-mode `command:` under a become_user with no creatable home, whose
  # basic.py init still warned about the remote_tmp fallback) printed that
  # warning in real ansible, and only then its `skipping:` line. The skip
  # display paths print their status line inline instead of going through
  # #display_result, so they route the shared emitter themselves - these
  # tests pin that emitter's own contract.
  describe ".emit_result_warnings" do
    it "prints each warning as a [WARNING] line, event-shaped ones by their msg" do
      plain = "capture-test-skip-plain-#{Random::Secure.hex(4)}"
      evented = "capture-test-skip-event-#{Random::Secure.hex(4)}"
      result = JSON.parse({
        "skipped"  => true,
        "warnings" => [
          plain,
          {"event" => {"msg" => evented}, "__ansible_type" => "WarningSummary"},
        ],
      }.to_json)

      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.emit_result_warnings(result)
      end

      stderr.must_include("[WARNING]: #{plain}")
      stderr.must_include("[WARNING]: #{evented}")
    end

    it "prints a repeated warning text once per run like Display.warning" do
      text = "capture-test-skip-once-#{Random::Secure.hex(4)}"
      result = JSON.parse({"skipped" => true, "warnings" => [text, text]}.to_json)

      _, stderr = capture_stderr_fd do
        Krikri::ResultDisplay.emit_result_warnings(result)
        Krikri::ResultDisplay.emit_result_warnings(result)
      end

      stderr.scan("[WARNING]: #{text}").size.must_equal(1)
    end
  end

  # Issue #1660: ansible's Display.deprecated returns before printing
  # anything - the one-time "can be disabled" hint included - while
  # DEPRECATION_WARNINGS is false, but the deprecated feature still runs and
  # its entry still rides the task result. So the gate sits on the console
  # write only: a held-back block keeps carrying its result entry.
  #
  # exclusive!: the env var is process-wide, and a concurrent test that
  # spawns krikri-playbook would inherit it and lose its own deprecations.
  describe ".deprecation_warnings_enabled?" do
    exclusive!

    private def with_deprecation_warnings(value : String, &)
      saved = ENV["ANSIBLE_DEPRECATION_WARNINGS"]?
      begin
        ENV["ANSIBLE_DEPRECATION_WARNINGS"] = value
        yield
      ensure
        if saved
          ENV["ANSIBLE_DEPRECATION_WARNINGS"] = saved
        else
          ENV.delete("ANSIBLE_DEPRECATION_WARNINGS")
        end
      end
    end

    it "prints no deprecation block and no hint while the setting is false" do
      with_deprecation_warnings("False") do
        _, stderr = capture_stderr_fd do
          Krikri::ResultDisplay.emit_core_deprecation("capture-test-suppressed-#{Random::Secure.hex(4)}")
          Krikri::DeprecationHint.print_hint_once
        end
        stderr.must_be_empty
      end
    end

    it "still holds a captured block and its result entry while the setting is false" do
      with_deprecation_warnings("False") do
        origin = "Origin: capture-test-disabled-#{Random::Secure.hex(4)}.j2"
        held = Krikri::ResultDisplay.capture_stderr do
          Krikri::ResultDisplay.emit_top_level_fact_deprecation(origin)
        end

        held.pending_deprecations.size.must_equal(1)
        held.pending_deprecations.first.entry.wont_be_nil
        _, stderr = capture_stderr_fd { held.emit }
        stderr.must_be_empty
      end
    end

    it "prints the block again once the setting is true" do
      with_deprecation_warnings("True") do
        text = "capture-test-visible-#{Random::Secure.hex(4)}"
        _, stderr = capture_stderr_fd do
          Krikri::ResultDisplay.emit_core_deprecation(text)
        end
        stderr.must_include("[DEPRECATION WARNING]: #{text}")
      end
    end
  end
end
