describe "divergence corpus" do
  it "replays 3727-script-trailing-backslash" do
    expected, actual, report = divergence_transcripts(3727, "script-trailing-backslash")
    assert_equal(expected, actual, report)
  end
end
