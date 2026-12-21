describe "divergence corpus" do
  it "replays 3160-package-dnf-duplicate-failures" do
    expected, actual, report = divergence_transcripts(3160, "package-dnf-duplicate-failures")
    assert_equal(expected, actual, report)
  end
end
