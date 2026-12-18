describe "divergence corpus" do
  it "replays 3037-varnish-systemd-glob-service-name" do
    expected, actual, report = divergence_transcripts(3037, "varnish-systemd-glob-service-name")
    assert_equal(expected, actual, report)
  end
end
