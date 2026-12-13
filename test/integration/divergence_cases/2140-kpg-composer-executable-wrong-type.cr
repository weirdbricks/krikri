describe "divergence corpus" do
  it "replays 2140-kpg-composer-executable-wrong-type" do
    expected, actual, report = divergence_transcripts(2140, "kpg-composer-executable-wrong-type")
    assert_equal(expected, actual, report)
  end
end
