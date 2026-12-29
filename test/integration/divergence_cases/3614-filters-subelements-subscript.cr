describe "divergence corpus" do
  it "replays 3614-filters-subelements-subscript" do
    expected, actual, report = divergence_transcripts(3614, "filters-subelements-subscript")
    assert_equal(expected, actual, report)
  end
end
