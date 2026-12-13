describe "divergence corpus" do
  it "replays 2515-justereseau-cloudflare-acme-install-cert-index-var" do
    expected, actual, report = divergence_transcripts(2515, "justereseau-cloudflare-acme-install-cert-index-var")
    assert_equal(expected, actual, report)
  end
end
