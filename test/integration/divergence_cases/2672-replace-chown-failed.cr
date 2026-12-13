describe "divergence corpus" do
  it "replays 2672-replace-chown-failed" do
    # The recording needs an unprivileged run: a privileged chown of a procfs
    # file is not refused on every kernel, and the case must never mutate the
    # machine to find out (same guard as issue #2652's lineinfile case).
    skip("needs an unprivileged run: root chown is not refused") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(2672, "replace-chown-failed")
    assert_equal(expected, actual, report)
  end
end
