describe "divergence corpus" do
  it "replays 2603-get-certificate-result-shape" do
    expected, actual, report = divergence_transcripts(2603, "get-certificate-result-shape")
    assert_equal(expected, actual, report)
  end
end
