describe "divergence corpus" do
  it "replays 3471-with-file-missing" do
    expected, actual, report = divergence_transcripts(3471, "with-file-missing")
    assert_equal(expected, actual, report)
  end
end
