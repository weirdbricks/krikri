describe "divergence corpus" do
  it "replays 3567-block-tag-undefined-lookup-term" do
    expected, actual, report = divergence_transcripts(3567, "block-tag-undefined-lookup-term")
    assert_equal(expected, actual, report)
  end
end
