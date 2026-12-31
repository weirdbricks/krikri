describe "divergence corpus" do
  it "replays 3705-ternary-number-grammar" do
    expected, actual, report = divergence_transcripts(3705, "ternary-number-grammar")
    assert_equal(expected, actual, report)
  end
end
