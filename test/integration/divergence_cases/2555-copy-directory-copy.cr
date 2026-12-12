describe "divergence corpus" do
  it "replays 2555-copy-directory-copy" do
    expected, actual, report = divergence_transcripts(2555, "copy-directory-copy")
    assert_equal(expected, actual, report)
  end
end
