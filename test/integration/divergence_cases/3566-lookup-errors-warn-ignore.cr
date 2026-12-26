describe "divergence corpus" do
  it "replays 3566-lookup-errors-warn-ignore" do
    expected, actual, report = divergence_transcripts(3566, "lookup-errors-warn-ignore")
    assert_equal(expected, actual, report)
  end
end
