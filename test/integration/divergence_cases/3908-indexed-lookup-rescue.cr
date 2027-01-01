describe "divergence corpus" do
  it "replays 3908-indexed-lookup-rescue" do
    expected, actual, report = divergence_transcripts(3908, "indexed-lookup-rescue")
    assert_equal(expected, actual, report)
  end
end
