describe "divergence corpus" do
  it "replays 2712-inventory-directory-cross-file-group-vars" do
    expected, actual, report = divergence_transcripts(2712, "inventory-directory-cross-file-group-vars")
    assert_equal(expected, actual, report)
  end
end
