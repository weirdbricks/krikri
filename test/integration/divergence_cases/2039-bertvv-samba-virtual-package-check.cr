describe "divergence corpus" do
  it "replays 2039-bertvv-samba-virtual-package-check" do
    expected, actual, report = divergence_transcripts(2039, "bertvv-samba-virtual-package-check")
    assert_equal(expected, actual, report)
  end
end
