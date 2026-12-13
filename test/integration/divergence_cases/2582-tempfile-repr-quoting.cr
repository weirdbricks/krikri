describe "divergence corpus" do
  it "replays 2582-tempfile-repr-quoting" do
    expected, actual, report = divergence_transcripts(2582, "tempfile-repr-quoting")
    assert_equal(expected, actual, report)
  end
end
