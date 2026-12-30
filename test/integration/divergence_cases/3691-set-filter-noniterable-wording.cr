describe "divergence corpus" do
  it "replays 3691-set-filter-noniterable-wording" do
    expected, actual, report = divergence_transcripts(3691, "set-filter-noniterable-wording")
    assert_equal(expected, actual, report)
  end
end
