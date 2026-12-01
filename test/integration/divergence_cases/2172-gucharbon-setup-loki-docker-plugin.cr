describe "divergence corpus" do
  it "replays 2172-gucharbon-setup-loki-docker-plugin" do
    expected, actual, report = divergence_transcripts(2172, "gucharbon-setup-loki-docker-plugin")
    assert_equal(expected, actual, report)
  end
end
