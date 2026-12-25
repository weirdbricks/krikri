describe "divergence corpus" do
  it "replays 3391-nsupdate-ttl-uint32" do
    expected, actual, report = divergence_transcripts(3391, "nsupdate-ttl-uint32")
    assert_equal(expected, actual, report)
  end
end
