describe "divergence corpus" do
  it "replays 3659-regex-match-type-ignored" do
    expected, actual, report = divergence_transcripts(3659, "regex-match-type-ignored")
    assert_equal(expected, actual, report)
  end
end
