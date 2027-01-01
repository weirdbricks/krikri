describe "divergence corpus" do
  it "replays 3901-rekey-bool-int-collision" do
    expected, actual, report = divergence_transcripts(3901, "rekey-bool-int-collision")
    assert_equal(expected, actual, report)
  end
end
