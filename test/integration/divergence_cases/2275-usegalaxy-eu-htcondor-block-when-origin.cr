describe "divergence corpus" do
  it "replays 2275-usegalaxy-eu-htcondor-block-when-origin" do
    expected, actual, report = divergence_transcripts(2275, "usegalaxy-eu-htcondor-block-when-origin")
    assert_equal(expected, actual, report)
  end
end
