describe "divergence corpus" do
  it "replays 2994-dnf-missing-package-probe" do
    expected, actual, report = divergence_transcripts(2994, "dnf-missing-package-probe")
    assert_equal(expected, actual, report)
  end
end
