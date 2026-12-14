describe "divergence corpus" do
  it "replays 2769-win-path-filters" do
    expected, actual, report = divergence_transcripts(2769, "win-path-filters")
    assert_equal(expected, actual, report)
  end
end
