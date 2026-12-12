describe "divergence corpus" do
  it "replays 2544-compose-stderr-and-ps-shapes" do
    expected, actual, report = divergence_transcripts(2544, "compose-stderr-and-ps-shapes")
    assert_equal(expected, actual, report)
  end
end
