describe "divergence corpus" do
  it "replays 3786-with-dict-raw-key-payload" do
    expected, actual, report = divergence_transcripts(3786, "with-dict-raw-key-payload")
    assert_equal(expected, actual, report)
  end
end
