describe "divergence corpus" do
  it "replays 2174-l3d-resolvconf-chattr-missing" do
    expected, actual, report = divergence_transcripts(2174, "l3d-resolvconf-chattr-missing")
    assert_equal(expected, actual, report)
  end
end
