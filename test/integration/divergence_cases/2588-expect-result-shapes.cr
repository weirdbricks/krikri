describe "divergence corpus" do
  it "replays 2588-expect-result-shapes" do
    expected, actual, report = divergence_transcripts(2588, "expect-result-shapes")
    assert_equal(expected, actual, report)
  end
end
