describe "divergence corpus" do
  it "replays 3905-slice-literal-bounds" do
    expected, actual, report = divergence_transcripts(3905, "slice-literal-bounds")
    assert_equal(expected, actual, report)
  end
end
