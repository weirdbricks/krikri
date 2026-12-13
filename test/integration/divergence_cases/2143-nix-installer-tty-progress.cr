describe "divergence corpus" do
  it "replays 2143-nix-installer-tty-progress" do
    expected, actual, report = divergence_transcripts(2143, "nix-installer-tty-progress")
    assert_equal(expected, actual, report)
  end
end
