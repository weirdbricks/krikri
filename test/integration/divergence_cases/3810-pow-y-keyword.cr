describe "divergence corpus" do
  it "replays 3810-pow-y-keyword" do
    expected, actual, report = divergence_transcripts(3810, "pow-y-keyword")
    assert_equal(expected, actual, report)
  end
end
