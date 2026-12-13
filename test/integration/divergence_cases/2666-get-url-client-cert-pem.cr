describe "divergence corpus" do
  it "replays 2666-get-url-client-cert-pem" do
    expected, actual, report = divergence_transcripts(2666, "get-url-client-cert-pem")
    assert_equal(expected, actual, report)
  end
end
