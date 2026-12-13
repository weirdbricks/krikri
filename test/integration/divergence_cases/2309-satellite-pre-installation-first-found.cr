describe "divergence corpus" do
  it "replays 2309-satellite-pre-installation-first-found" do
    expected, actual, report = divergence_transcripts(2309, "satellite-pre-installation-first-found")
    assert_equal(expected, actual, report)
  end
end
