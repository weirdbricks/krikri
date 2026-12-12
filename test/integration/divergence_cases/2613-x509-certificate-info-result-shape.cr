describe "divergence corpus" do
  it "replays 2613-x509-certificate-info-result-shape" do
    expected, actual, report = divergence_transcripts(2613, "x509-certificate-info-result-shape")
    assert_equal(expected, actual, report)
  end
end
