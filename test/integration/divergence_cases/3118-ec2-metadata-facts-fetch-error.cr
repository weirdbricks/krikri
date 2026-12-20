describe "divergence corpus" do
  it "replays 3118-ec2-metadata-facts-fetch-error" do
    expected, actual, report = divergence_transcripts(3118, "ec2-metadata-facts-fetch-error")
    assert_equal(expected, actual, report)
  end
end
