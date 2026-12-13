describe "divergence corpus" do
  it "replays 2618-lvg-dm-mapper" do
    expected, actual, report = divergence_transcripts(2618, "lvg-dm-mapper")
    assert_equal(expected, actual, report)
  end
end
