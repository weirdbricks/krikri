describe "divergence corpus" do
  it "replays 3823-sort-numeric-path-index" do
    expected, actual, report = divergence_transcripts(3823, "sort-numeric-path-index")
    assert_equal(expected, actual, report)
  end
end
