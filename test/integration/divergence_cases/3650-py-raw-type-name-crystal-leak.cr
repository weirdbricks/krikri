describe "divergence corpus" do
  it "replays 3650-py-raw-type-name-crystal-leak" do
    expected, actual, report = divergence_transcripts(3650, "py-raw-type-name-crystal-leak")
    assert_equal(expected, actual, report)
  end
end
