describe "divergence corpus" do
  it "replays 2423-cloudtooling-springboot-copy-dist-archive" do
    expected, actual, report = divergence_transcripts(2423, "cloudtooling-springboot-copy-dist-archive")
    assert_equal(expected, actual, report)
  end
end
