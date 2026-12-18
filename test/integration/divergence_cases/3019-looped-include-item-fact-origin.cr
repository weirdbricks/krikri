describe "divergence corpus" do
  it "replays 3019-looped-include-item-fact-origin" do
    expected, actual, report = divergence_transcripts(3019, "looped-include-item-fact-origin")
    assert_equal(expected, actual, report)
  end
end
