describe "divergence corpus" do
  it "replays 2451-petermosmans-apache2-security-conf-label" do
    expected, actual, report = divergence_transcripts(2451, "petermosmans-apache2-security-conf-label")
    assert_equal(expected, actual, report)
  end
end
