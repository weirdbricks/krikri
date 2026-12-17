describe "divergence corpus" do
  it "replays 3013-dnf-fatal-gpg-signature-check" do
    expected, actual, report = divergence_transcripts(3013, "dnf-fatal-gpg-signature-check")
    assert_equal(expected, actual, report)
  end
end
