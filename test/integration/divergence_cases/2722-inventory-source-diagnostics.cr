describe "divergence corpus" do
  it "replays 2722-inventory-source-diagnostics" do
    expected, actual, report = divergence_transcripts(2722, "inventory-source-diagnostics")
    assert_equal(expected, actual, report)
  end
end
