describe "divergence corpus" do
  it "replays 2424-cmusei-fixbuf-crb-repository-dnf-config-manager" do
    expected, actual, report = divergence_transcripts(2424, "cmusei-fixbuf-crb-repository-dnf-config-manager")
    assert_equal(expected, actual, report)
  end
end
