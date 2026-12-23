describe "divergence corpus" do
  it "replays 3226-inhumantsar-eks-create-worker-security-group" do
    expected, actual, report = divergence_transcripts(3226, "inhumantsar-eks-create-worker-security-group")
    assert_equal(expected, actual, report)
  end
end
