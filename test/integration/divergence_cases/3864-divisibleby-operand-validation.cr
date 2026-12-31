describe "divergence corpus" do
  it "replays 3864-divisibleby-operand-validation" do
    expected, actual, report = divergence_transcripts(3864, "divisibleby-operand-validation")
    assert_equal(expected, actual, report)
  end
end
