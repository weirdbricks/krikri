describe "divergence corpus" do
  it "replays 2654-kpg-openssl-csr-check-mode-result-shape" do
    expected, actual, report = divergence_transcripts(2654, "kpg-openssl-csr-check-mode-result-shape")
    assert_equal(expected, actual, report)
  end
end
