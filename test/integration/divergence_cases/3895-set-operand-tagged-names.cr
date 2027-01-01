describe "divergence corpus" do
  it "replays 3895-set-operand-tagged-names" do
    expected, actual, report = divergence_transcripts(3895, "set-operand-tagged-names")
    assert_equal(expected, actual, report)
  end
end
