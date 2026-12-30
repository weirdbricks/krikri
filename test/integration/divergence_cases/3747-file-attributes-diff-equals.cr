describe "divergence corpus" do
  it "replays 3747-file-attributes-diff-equals" do
    expected, actual, report = divergence_transcripts(3747, "file-attributes-diff-equals")
    assert_equal(expected, actual, report)
  end
end
