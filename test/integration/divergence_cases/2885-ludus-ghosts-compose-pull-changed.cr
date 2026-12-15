describe "divergence corpus" do
  it "replays 2885-ludus-ghosts-compose-pull-changed" do
    expected, actual, report = divergence_transcripts(2885, "ludus-ghosts-compose-pull-changed")
    assert_equal(expected, actual, report)
  end
end
