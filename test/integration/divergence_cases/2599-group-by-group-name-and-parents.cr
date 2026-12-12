describe "divergence corpus" do
  it "replays 2599-group-by-group-name-and-parents" do
    expected, actual, report = divergence_transcripts(2599, "group-by-group-name-and-parents")
    assert_equal(expected, actual, report)
  end
end
