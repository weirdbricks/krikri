describe "divergence corpus" do
  it "replays 2162-l3d-ntp-first-found-params-deprecation" do
    expected, actual, report = divergence_transcripts(2162, "l3d-ntp-first-found-params-deprecation")
    assert_equal(expected, actual, report)
  end
end
