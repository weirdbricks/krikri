describe "divergence corpus" do
  it "replays 2618-lvg-vgs-check-rc" do
    expected, actual, report = divergence_transcripts(2618, "lvg-vgs-check-rc")
    assert_equal(expected, actual, report)
  end
end
