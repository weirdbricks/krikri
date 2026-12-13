describe "divergence corpus" do
  it "replays 2719-multiple-inventory-sources" do
    expected, actual, report = divergence_transcripts(2719, "multiple-inventory-sources")
    assert_equal(expected, actual, report)
  end
end
