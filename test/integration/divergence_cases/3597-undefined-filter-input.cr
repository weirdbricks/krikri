describe "divergence corpus" do
  it "replays 3597-undefined-filter-input" do
    expected, actual, report = divergence_transcripts(3597, "undefined-filter-input")
    assert_equal(expected, actual, report)
  end
end
