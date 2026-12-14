describe "divergence corpus" do
  it "replays 2792-inventory-file-per-host" do
    expected, actual, report = divergence_transcripts(2792, "inventory-file-per-host")
    assert_equal(expected, actual, report)
  end
end
