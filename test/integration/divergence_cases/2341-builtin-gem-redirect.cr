describe "divergence corpus" do
  it "replays 2341-builtin-gem-redirect" do
    expected, actual, report = divergence_transcripts(2341, "builtin-gem-redirect")
    assert_equal(expected, actual, report)
  end
end
