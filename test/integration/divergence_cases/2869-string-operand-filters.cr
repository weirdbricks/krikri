describe "divergence corpus" do
  it "replays 2869-string-operand-filters" do
    expected, actual, report = divergence_transcripts(2869, "string-operand-filters")
    assert_equal(expected, actual, report)
  end
end
