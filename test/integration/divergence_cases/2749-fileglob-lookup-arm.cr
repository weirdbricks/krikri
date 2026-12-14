describe "divergence corpus" do
  it "replays 2749-fileglob-lookup-arm" do
    expected, actual, report = divergence_transcripts(2749, "fileglob-lookup-arm")
    assert_equal(expected, actual, report)
  end
end
