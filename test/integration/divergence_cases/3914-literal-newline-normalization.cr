describe "divergence corpus" do
  it "replays 3914-literal-newline-normalization" do
    expected, actual, report = divergence_transcripts(3914, "literal-newline-normalization")
    assert_equal(expected, actual, report)
  end
end
