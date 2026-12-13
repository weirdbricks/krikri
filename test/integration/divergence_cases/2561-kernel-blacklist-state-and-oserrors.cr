describe "divergence corpus" do
  it "replays 2561-kernel-blacklist-state-and-oserrors" do
    # The K6/K7 tasks depend on permission bits binding, which they do
    # not for root: the pinned Errno-13 failures cannot arise, so skip
    # rather than report a phantom divergence (see the case's NOTES.md).
    skip("permission bits do not bind root") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(2561, "kernel-blacklist-state-and-oserrors")
    assert_equal(expected, actual, report)
  end
end
