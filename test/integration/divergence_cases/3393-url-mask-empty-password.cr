describe "divergence corpus" do
  it "replays 3393-url-mask-empty-password" do
    expected, actual, report = divergence_transcripts(3393, "url-mask-empty-password")
    assert_equal(expected, actual, report)
  end
end
