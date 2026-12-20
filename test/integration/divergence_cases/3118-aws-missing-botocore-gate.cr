describe "divergence corpus" do
  it "replays 3118-aws-missing-botocore-gate" do
    expected, actual, report = divergence_transcripts(3118, "aws-missing-botocore-gate")
    assert_equal(expected, actual, report)
  end
end
