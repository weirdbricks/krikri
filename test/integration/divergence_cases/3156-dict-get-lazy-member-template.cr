describe "divergence corpus" do
  it "replays 3156-dict-get-lazy-member-template" do
    expected, actual, report = divergence_transcripts(3156, "dict-get-lazy-member-template")
    assert_equal(expected, actual, report)
  end
end
