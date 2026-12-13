describe "divergence corpus" do
  it "replays 2713-constructed-compose-before-groups" do
    expected, actual, report = divergence_transcripts(2713, "constructed-compose-before-groups")
    assert_equal(expected, actual, report)
  end
end
