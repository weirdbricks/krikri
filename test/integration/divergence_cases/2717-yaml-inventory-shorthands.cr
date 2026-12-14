describe "divergence corpus" do
  it "replays 2717-yaml-inventory-shorthands" do
    expected, actual, report = divergence_transcripts(2717, "yaml-inventory-shorthands")
    assert_equal(expected, actual, report)
  end
end
