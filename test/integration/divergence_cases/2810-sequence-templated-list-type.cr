describe "divergence corpus" do
  it "replays 2810-sequence-templated-list-type" do
    expected, actual, report = divergence_transcripts(2810, "sequence-templated-list-type")
    assert_equal(expected, actual, report)
  end
end
