describe "divergence corpus" do
  it "replays 2149-aem-dispatcher-tarball-tokens" do
    expected, actual, report = divergence_transcripts(2149, "aem-dispatcher-tarball-tokens")
    assert_equal(expected, actual, report)
  end
end
