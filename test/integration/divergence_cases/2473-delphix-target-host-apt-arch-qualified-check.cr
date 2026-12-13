describe "divergence corpus" do
  it "replays 2473-delphix-target-host-apt-arch-qualified-check" do
    expected, actual, report = divergence_transcripts(2473, "delphix-target-host-apt-arch-qualified-check")
    assert_equal(expected, actual, report)
  end
end
