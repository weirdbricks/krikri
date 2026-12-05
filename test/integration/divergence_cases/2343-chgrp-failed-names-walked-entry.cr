describe "divergence corpus" do
  it "replays 2343-chgrp-failed-names-walked-entry" do
    # The recording needs an unprivileged run: the walk's failing member is a
    # path only a non-root user is refused on in every environment, and a
    # privileged chgrp of it would be a machine mutation no corpus case may do.
    skip("needs an unprivileged run: root chgrp is not refused") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(2343, "chgrp-failed-names-walked-entry")
    assert_equal(expected, actual, report)
  end
end
