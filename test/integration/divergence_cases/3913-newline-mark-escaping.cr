describe "divergence corpus" do
  it "replays 3913-newline-mark-escaping" do
    expected, actual, report = divergence_transcripts(3913, "newline-mark-escaping")
    assert_equal(expected, actual, report)
  end
end
