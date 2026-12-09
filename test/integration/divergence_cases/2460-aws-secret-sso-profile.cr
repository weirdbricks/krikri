describe "divergence corpus" do
  it "replays 2460-aws-secret-sso-profile" do
    expected, actual, report = divergence_transcripts(2460, "aws-secret-sso-profile")
    assert_equal(expected, actual, report)
  end
end
