describe "divergence corpus" do
  it "replays 2658-kpg-openssl-pkcs12-check-mode" do
    expected, actual, report = divergence_transcripts(2658, "kpg-openssl-pkcs12-check-mode")
    assert_equal(expected, actual, report)
  end
end
