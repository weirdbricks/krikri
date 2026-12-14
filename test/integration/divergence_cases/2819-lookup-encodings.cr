describe "divergence corpus" do
  it "replays 2819-lookup-encodings" do
    expected, actual, report = divergence_transcripts(2819, "lookup-encodings")
    assert_equal(expected, actual, report)
  end
end
