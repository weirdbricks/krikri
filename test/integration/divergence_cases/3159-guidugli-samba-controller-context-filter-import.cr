describe "divergence corpus" do
  it "replays 3159-guidugli-samba-controller-context-filter-import" do
    expected, actual, report = divergence_transcripts(3159, "guidugli-samba-controller-context-filter-import")
    assert_equal(expected, actual, report)
  end
end
