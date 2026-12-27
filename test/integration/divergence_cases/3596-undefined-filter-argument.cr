describe "divergence corpus" do
  it "replays 3596-undefined-filter-argument" do
    expected, actual, report = divergence_transcripts(3596, "undefined-filter-argument")
    assert_equal(expected, actual, report)
  end
end
