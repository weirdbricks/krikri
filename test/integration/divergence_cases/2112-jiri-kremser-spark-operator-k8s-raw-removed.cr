describe "divergence corpus" do
  it "replays 2112-jiri-kremser-spark-operator-k8s-raw-removed" do
    expected, actual, report = divergence_transcripts(2112, "jiri-kremser-spark-operator-k8s-raw-removed")
    assert_equal(expected, actual, report)
  end
end
