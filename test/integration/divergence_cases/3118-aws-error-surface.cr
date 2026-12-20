describe "divergence corpus" do
  it "replays 3118-aws-error-surface" do
    expected, actual, report = divergence_transcripts(3118, "aws-error-surface")
    assert_equal(expected, actual, report)
  end
end
