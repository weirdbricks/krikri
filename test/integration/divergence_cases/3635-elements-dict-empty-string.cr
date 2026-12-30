describe "divergence corpus" do
  it "replays 3635-elements-dict-empty-string" do
    expected, actual, report = divergence_transcripts(3635, "elements-dict-empty-string")
    assert_equal(expected, actual, report)
  end
end
