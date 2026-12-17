describe "divergence corpus" do
  it "replays 2985-dnf-installed-state-repo-probe" do
    expected, actual, report = divergence_transcripts(2985, "dnf-installed-state-repo-probe")
    assert_equal(expected, actual, report)
  end
end
