describe "divergence corpus" do
  it "replays 2938-set-fact-copy-fact-warning-tag" do
    expected, actual, report = divergence_transcripts(2938, "set-fact-copy-fact-warning-tag")
    assert_equal(expected, actual, report)
  end
end
