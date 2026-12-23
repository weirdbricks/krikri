describe "divergence corpus" do
  it "replays 3230-environment-precedes-args" do
    expected, actual, report = divergence_transcripts(3230, "environment-precedes-args")
    assert_equal(expected, actual, report)
  end
end
