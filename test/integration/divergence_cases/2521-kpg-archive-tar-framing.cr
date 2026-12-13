describe "divergence corpus" do
  it "replays 2521-kpg-archive-tar-framing" do
    expected, actual, report = divergence_transcripts(2521, "kpg-archive-tar-framing")
    assert_equal(expected, actual, report)
  end
end
