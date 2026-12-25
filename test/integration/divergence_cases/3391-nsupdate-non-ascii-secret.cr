describe "divergence corpus" do
  it "replays 3391-nsupdate-non-ascii-secret" do
    expected, actual, report = divergence_transcripts(3391, "nsupdate-non-ascii-secret")
    assert_equal(expected, actual, report)
  end
end
