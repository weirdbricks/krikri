describe "divergence corpus" do
  it "replays 2221-nix-version-name-check-skipped-shell" do
    expected, actual, report = divergence_transcripts(2221, "nix-version-name-check-skipped-shell")
    assert_equal(expected, actual, report)
  end
end
