describe "divergence corpus" do
  it "replays 2342-darkwizard242-terraforming-gem" do
    expected, actual, report = divergence_transcripts(2342, "darkwizard242-terraforming-gem")
    assert_equal(expected, actual, report)
  end
end
