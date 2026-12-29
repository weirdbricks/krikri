describe "divergence corpus" do
  it "replays 3618-lookup-file-vault" do
    expected, actual, report = divergence_transcripts(3618, "lookup-file-vault")
    assert_equal(expected, actual, report)
  end
end
