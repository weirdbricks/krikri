describe "divergence corpus" do
  it "replays 2753-together-nested-non-list-term" do
    expected, actual, report = divergence_transcripts(2753, "together-nested-non-list-term")
    assert_equal(expected, actual, report)
  end
end
