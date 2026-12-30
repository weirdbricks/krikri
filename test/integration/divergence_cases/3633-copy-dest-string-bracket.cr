describe "divergence corpus" do
  it "replays 3633-copy-dest-string-bracket" do
    expected, actual, report = divergence_transcripts(3633, "copy-dest-string-bracket")
    assert_equal(expected, actual, report)
  end
end
