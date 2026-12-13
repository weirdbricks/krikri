describe "divergence corpus" do
  it "replays 2115-pacifica-empty-service-facts" do
    expected, actual, report = divergence_transcripts(2115, "pacifica-empty-service-facts")
    assert_equal(expected, actual, report)
  end
end
