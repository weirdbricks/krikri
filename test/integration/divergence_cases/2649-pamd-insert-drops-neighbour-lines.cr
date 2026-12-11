describe "divergence corpus" do
  it "replays 2649-pamd-insert-drops-neighbour-lines" do
    expected, actual, report = divergence_transcripts(2649, "pamd-insert-drops-neighbour-lines")
    assert_equal(expected, actual, report)
  end
end
