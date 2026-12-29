describe "divergence corpus" do
  it "replays 3614-filters-inner-name-errors" do
    expected, actual, report = divergence_transcripts(3614, "filters-inner-name-errors")
    assert_equal(expected, actual, report)
  end
end
