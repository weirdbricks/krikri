describe "divergence corpus" do
  it "replays 2502-ludus-ghosts-compose-pull-check" do
    expected, actual, report = divergence_transcripts(2502, "ludus-ghosts-compose-pull-check")
    assert_equal(expected, actual, report)
  end
end
