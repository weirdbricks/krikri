describe "divergence corpus" do
  it "replays 3153-service-systemd-module-shapes" do
    expected, actual, report = divergence_transcripts(3153, "service-systemd-module-shapes")
    assert_equal(expected, actual, report)
  end
end
