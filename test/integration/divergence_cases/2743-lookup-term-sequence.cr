describe "divergence corpus" do
  it "replays 2743-lookup-term-sequence" do
    expected, actual, report = divergence_transcripts(2743, "lookup-term-sequence")
    assert_equal(expected, actual, report)
  end
end
