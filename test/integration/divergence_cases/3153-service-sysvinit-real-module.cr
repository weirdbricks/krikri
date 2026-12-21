describe "divergence corpus" do
  it "replays 3153-service-sysvinit-real-module" do
    expected, actual, report = divergence_transcripts(3153, "service-sysvinit-real-module")
    assert_equal(expected, actual, report)
  end
end
