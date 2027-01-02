describe "divergence corpus" do
  it "replays 3985-list-filter-iterable" do
    expected, actual, report = divergence_transcripts(3985, "list-filter-iterable")
    assert_equal(expected, actual, report)
  end
end
