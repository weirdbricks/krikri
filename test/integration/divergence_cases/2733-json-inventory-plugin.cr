describe "divergence corpus" do
  it "replays 2733-json-inventory-plugin" do
    expected, actual, report = divergence_transcripts(2733, "json-inventory-plugin")
    assert_equal(expected, actual, report)
  end
end
