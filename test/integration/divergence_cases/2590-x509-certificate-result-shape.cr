describe "divergence corpus" do
  it "replays 2590-x509-certificate-result-shape" do
    expected, actual, report = divergence_transcripts(2590, "x509-certificate-result-shape")
    assert_equal(expected, actual, report)
  end
end
