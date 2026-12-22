describe "divergence corpus" do
  it "replays 3178-ec2-instance-remote-dispatch" do
    expected, actual, report = divergence_transcripts(3178, "ec2-instance-remote-dispatch")
    assert_equal(expected, actual, report)
  end
end
