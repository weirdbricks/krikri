describe "divergence corpus" do
  it "replays 2312-rhel9-stig-library-dirs-link-no-src" do
    expected, actual, report = divergence_transcripts(2312, "rhel9-stig-library-dirs-link-no-src")
    assert_equal(expected, actual, report)
  end
end
