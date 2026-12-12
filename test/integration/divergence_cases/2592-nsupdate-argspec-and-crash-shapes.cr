describe "divergence corpus" do
  it "replays 2592-nsupdate-argspec-and-crash-shapes" do
    expected, actual, report = divergence_transcripts(2592, "nsupdate-argspec-and-crash-shapes")
    assert_equal(expected, actual, report)
  end
end
