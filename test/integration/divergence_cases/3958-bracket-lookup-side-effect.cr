describe "divergence corpus" do
  it "replays 3958-bracket-lookup-side-effect" do
    expected, actual, report = divergence_transcripts(3958, "bracket-lookup-side-effect")
    assert_equal(expected, actual, report)
  end
end
