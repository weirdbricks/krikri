describe "divergence corpus" do
  it "replays 3604-filter-core-parity" do
    expected, actual, report = divergence_transcripts(3604, "filter-core-parity")
    assert_equal(expected, actual, report)
  end
end
