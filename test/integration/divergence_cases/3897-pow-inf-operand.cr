describe "divergence corpus" do
  it "replays 3897-pow-inf-operand" do
    expected, actual, report = divergence_transcripts(3897, "pow-inf-operand")
    assert_equal(expected, actual, report)
  end
end
