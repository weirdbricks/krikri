describe "divergence corpus" do
  it "replays 2519-kpg-composer-bool-type" do
    expected, actual, report = divergence_transcripts(2519, "kpg-composer-bool-type")
    assert_equal(expected, actual, report)
  end
end
