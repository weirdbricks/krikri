describe "divergence corpus" do
  it "replays 3155-timezone-systemd-and-nosystemd" do
    expected, actual, report = divergence_transcripts(3155, "timezone-systemd-and-nosystemd")
    assert_equal(expected, actual, report)
  end
end
