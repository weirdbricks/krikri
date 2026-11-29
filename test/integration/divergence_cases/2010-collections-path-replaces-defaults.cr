describe "divergence corpus" do
  it "replays 2010-collections-path-replaces-defaults" do
    expected, actual, report = divergence_transcripts(2010, "collections-path-replaces-defaults")
    assert_equal(expected, actual, report)
  end
end
