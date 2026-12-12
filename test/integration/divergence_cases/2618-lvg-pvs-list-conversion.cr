describe "divergence corpus" do
  it "replays 2618-lvg-pvs-list-conversion" do
    expected, actual, report = divergence_transcripts(2618, "lvg-pvs-list-conversion")
    assert_equal(expected, actual, report)
  end
end
