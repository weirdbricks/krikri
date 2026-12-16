describe "divergence corpus" do
  it "replays 2926-no-log-verbosity-dump" do
    expected, actual, report = divergence_transcripts(2926, "no-log-verbosity-dump")
    assert_equal(expected, actual, report)
  end
end
