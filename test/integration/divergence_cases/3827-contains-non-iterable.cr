describe "divergence corpus" do
  it "replays 3827-contains-non-iterable" do
    expected, actual, report = divergence_transcripts(3827, "contains-non-iterable")
    assert_equal(expected, actual, report)
  end
end
