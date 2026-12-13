describe "divergence corpus" do
  it "replays 2411-thystips-gh-assets-mandatory-owner" do
    expected, actual, report = divergence_transcripts(2411, "thystips-gh-assets-mandatory-owner")
    assert_equal(expected, actual, report)
  end
end
