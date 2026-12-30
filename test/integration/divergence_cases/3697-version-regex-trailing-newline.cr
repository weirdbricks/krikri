describe "divergence corpus" do
  it "replays 3697-version-regex-trailing-newline" do
    expected, actual, report = divergence_transcripts(3697, "version-regex-trailing-newline")
    assert_equal(expected, actual, report)
  end
end
