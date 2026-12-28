describe "divergence corpus" do
  it "replays 3610-handrolled-template-lookup-options" do
    expected, actual, report = divergence_transcripts(3610, "handrolled-template-lookup-options")
    assert_equal(expected, actual, report)
  end
end
