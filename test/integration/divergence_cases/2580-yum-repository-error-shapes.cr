describe "divergence corpus" do
  it "replays 2580-yum-repository-error-shapes" do
    # The read-only-reposdir tasks need an unprivileged run: root ignores the
    # directory's 0555 mode and would succeed where the recording failed.
    skip("needs an unprivileged run: root writes into a 0555 dir") if PluginSpecHelper.running_as_root?
    expected, actual, report = divergence_transcripts(2580, "yum-repository-error-shapes")
    assert_equal(expected, actual, report)
  end
end
