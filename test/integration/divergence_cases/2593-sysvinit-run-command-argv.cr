describe "divergence corpus" do
  it "replays 2593-sysvinit-run-command-argv" do
    expected, actual, report = divergence_transcripts(2593, "sysvinit-run-command-argv")
    assert_equal(expected, actual, report)
  end
end
