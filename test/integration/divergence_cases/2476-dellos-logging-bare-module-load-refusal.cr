describe "divergence corpus" do
  it "replays 2476-dellos-logging-bare-module-load-refusal" do
    expected, actual, report = divergence_transcripts(2476, "dellos-logging-bare-module-load-refusal")
    assert_equal(expected, actual, report)
  end
end
