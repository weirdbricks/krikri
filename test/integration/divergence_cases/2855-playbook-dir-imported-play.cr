describe "divergence corpus" do
  it "replays 2855-playbook-dir-imported-play" do
    expected, actual, report = divergence_transcripts(2855, "playbook-dir-imported-play")
    assert_equal(expected, actual, report)
  end
end
