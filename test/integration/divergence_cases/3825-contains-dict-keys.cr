describe "divergence corpus" do
  it "replays 3825-contains-dict-keys" do
    expected, actual, report = divergence_transcripts(3825, "contains-dict-keys")
    assert_equal(expected, actual, report)
  end
end
