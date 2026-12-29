describe "divergence corpus" do
  it "replays 3616-no-parsed-inventory-partial-hosts" do
    expected, actual, report = divergence_transcripts(3616, "no-parsed-inventory-partial-hosts")
    assert_equal(expected, actual, report)
  end
end
