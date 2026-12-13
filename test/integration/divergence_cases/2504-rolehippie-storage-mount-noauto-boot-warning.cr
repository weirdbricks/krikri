describe "divergence corpus" do
  it "replays 2504-rolehippie-storage-mount-noauto-boot-warning" do
    expected, actual, report = divergence_transcripts(2504, "rolehippie-storage-mount-noauto-boot-warning")
    assert_equal(expected, actual, report)
  end
end
