describe "divergence corpus" do
  it "replays 3543-inventory-env-lookup" do
    expected, actual, report = divergence_transcripts(3543, "inventory-env-lookup")
    assert_equal(expected, actual, report)
  end
end
