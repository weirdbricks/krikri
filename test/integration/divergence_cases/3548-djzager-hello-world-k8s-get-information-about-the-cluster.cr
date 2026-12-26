describe "divergence corpus" do
  it "replays 3548-djzager-hello-world-k8s-get-information-about-the-cluster" do
    expected, actual, report = divergence_transcripts(3548, "djzager-hello-world-k8s-get-information-about-the-cluster")
    assert_equal(expected, actual, report)
  end
end
