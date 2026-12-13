describe "divergence corpus" do
  it "replays 2508-kpg-compose-pull-bool-type" do
    expected, actual, report = divergence_transcripts(2508, "kpg-compose-pull-bool-type")
    assert_equal(expected, actual, report)
  end
end
