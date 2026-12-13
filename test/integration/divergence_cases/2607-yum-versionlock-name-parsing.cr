describe "divergence corpus" do
  it "replays 2607-yum-versionlock-name-parsing" do
    expected, actual, report = divergence_transcripts(2607, "yum-versionlock-name-parsing")
    assert_equal(expected, actual, report)
  end
end
