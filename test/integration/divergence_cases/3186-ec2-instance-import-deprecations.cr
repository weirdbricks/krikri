describe "divergence corpus" do
  it "replays 3186-ec2-instance-import-deprecations" do
    expected, actual, report = divergence_transcripts(3186, "ec2-instance-import-deprecations")
    assert_equal(expected, actual, report)
  end
end
