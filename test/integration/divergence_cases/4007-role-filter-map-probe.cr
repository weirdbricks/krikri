describe "divergence corpus" do
  it "replays 4007-role-filter-map-probe" do
    expected, actual, report = divergence_transcripts(4007, "role-filter-map-probe")
    assert_equal(expected, actual, report)
  end
end
