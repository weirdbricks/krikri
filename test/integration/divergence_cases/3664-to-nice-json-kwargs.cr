describe "divergence corpus" do
  it "replays 3664-to-nice-json-kwargs" do
    expected, actual, report = divergence_transcripts(3664, "to-nice-json-kwargs")
    assert_equal(expected, actual, report)
  end
end
