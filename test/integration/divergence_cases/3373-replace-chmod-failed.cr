describe "divergence corpus" do
  it "replays 3373-replace-chmod-failed" do
    # The recording needs an unprivileged run: a privileged chmod of a procfs
    # file is not refused on every kernel, and the case must never mutate the
    # machine to find out (same guard as issue #2672's chown/chgrp case).
    skip("needs an unprivileged run: root chmod is not refused") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(3373, "replace-chmod-failed")
    assert_equal(expected, actual, report)
  end
end
