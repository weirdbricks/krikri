describe "divergence corpus" do
  it "replays 3714-escaped-quote-dotted-split" do
    expected, actual, report = divergence_transcripts(3714, "escaped-quote-dotted-split")
    assert_equal(expected, actual, report)
  end
end
