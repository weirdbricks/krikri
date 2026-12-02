describe "divergence corpus" do
  it "replays 2213-usegalaxy-eu-flower-find-empty-path" do
    expected, actual, report = divergence_transcripts(2213, "usegalaxy-eu-flower-find-empty-path")
    assert_equal(expected, actual, report)
  end
end
