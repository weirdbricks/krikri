describe "divergence corpus" do
  it "replays 0007-unstorable-engine-objects" do
    expected, actual, report = divergence_transcripts(7, "unstorable-engine-objects")
    assert_equal(expected, actual, report)
  end
end
