describe "divergence corpus" do
  it "replays 3750-apply-owner-group-mode-failures" do
    # The refused chown needs an unprivileged run: root may chown the file to
    # nobody, so the task would succeed and no failure transcript exists.
    skip("needs an unprivileged run: root chown is not refused") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(3750, "apply-owner-group-mode-failures")
    assert_equal(expected, actual, report)
  end
end
