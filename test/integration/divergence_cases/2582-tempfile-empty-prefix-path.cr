describe "divergence corpus" do
  it "replays 2582-tempfile-empty-prefix-path" do
    expected, actual, report = divergence_transcripts(2582, "tempfile-empty-prefix-path")
    assert_equal(expected, actual, report)
  end
end
