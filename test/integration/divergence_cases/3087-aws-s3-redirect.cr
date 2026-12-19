describe "divergence corpus" do
  it "replays 3087-aws-s3-redirect" do
    expected, actual, report = divergence_transcripts(3087, "aws-s3-redirect")
    assert_equal(expected, actual, report)
  end
end
