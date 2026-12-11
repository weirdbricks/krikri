describe "divergence corpus" do
  it "replays 2638-docker-volume-null-and-literal-dict" do
    expected, actual, report = divergence_transcripts(2638, "docker-volume-null-and-literal-dict")
    assert_equal(expected, actual, report)
  end
end
