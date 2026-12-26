describe "divergence corpus" do
  it "replays 3546-apt-deb-half-configured" do
    expected, actual, report = divergence_transcripts(3546, "apt-deb-half-configured")
    assert_equal(expected, actual, report)
  end
end
