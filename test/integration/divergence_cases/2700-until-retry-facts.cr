describe "divergence corpus" do
  it "replays 2700-until-retry-facts" do
    expected, actual, report = divergence_transcripts(2700, "until-retry-facts")
    assert_equal(expected, actual, report)
  end
end
