describe "divergence corpus" do
  it "replays 3619-synchronize-discovery-warning" do
    expected, actual, report = divergence_transcripts(3619, "synchronize-discovery-warning")
    assert_equal(expected, actual, report)
  end
end
