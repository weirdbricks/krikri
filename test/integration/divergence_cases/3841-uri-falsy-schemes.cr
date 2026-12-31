describe "divergence corpus" do
  it "replays 3841-uri-falsy-schemes" do
    expected, actual, report = divergence_transcripts(3841, "uri-falsy-schemes")
    assert_equal(expected, actual, report)
  end
end
