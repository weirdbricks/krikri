describe "divergence corpus" do
  it "replays 2370-hadenlabs-authorization-first-found-item-failure" do
    expected, actual, report = divergence_transcripts(2370, "hadenlabs-authorization-first-found-item-failure")
    assert_equal(expected, actual, report)
  end
end
