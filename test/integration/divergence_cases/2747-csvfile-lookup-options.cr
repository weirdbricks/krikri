describe "divergence corpus" do
  it "replays 2747-csvfile-lookup-options" do
    expected, actual, report = divergence_transcripts(2747, "csvfile-lookup-options")
    assert_equal(expected, actual, report)
  end
end
