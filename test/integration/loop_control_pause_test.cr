require "../minitest_helper"

# loop_control.pause waits between items (not before the first or after the
# last) and accepts floats. The corpus transcript cannot express wall-clock
# timing, so this measures playbook runs directly.
private def run_pause_playbook(item_count : Int32, pause : String) : Time::Span
  binary = File.expand_path("../../bin/krikri-playbook", __DIR__)
  playbook = PluginSpecHelper.tmp_path("pause-#{item_count}-#{pause}.yml")
  items = (1..item_count).map(&.to_s).join(", ")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      connection: local
      tasks:
        - name: paused loop
          debug:
            msg: "{{ item }}"
          loop: [#{items}]
          loop_control:
            pause: #{pause}
    YAML
  started = Time.instant
  output = IO::Memory.new
  status = Process.run(binary, [playbook], output: output, error: output)
  elapsed = Time.instant - started
  status.success?.must_equal(true, output.to_s)
  elapsed
end

describe "loop_control pause" do
  it "waits between items, not before the first or after the last" do
    single_base = run_pause_playbook(1, "0")
    single_paused = run_pause_playbook(1, "1.0")
    single_delta = (single_paused - single_base).total_seconds
    (single_delta < 0.7).must_equal(true, "single-item pause waited #{single_delta}s")

    triple_base = run_pause_playbook(3, "0")
    triple_paused = run_pause_playbook(3, "0.5")
    triple_delta = (triple_paused - triple_base).total_seconds
    (triple_delta >= 0.8).must_equal(true, "3-item pause waited #{triple_delta}s")
  end
end
