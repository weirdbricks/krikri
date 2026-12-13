describe "divergence corpus" do
  it "replays 2152-aem-dispatcher-apache-version-list-index" do
    expected, actual, report = divergence_transcripts(2152, "aem-dispatcher-apache-version-list-index")
    assert_equal(expected, actual, report)
  end
end
