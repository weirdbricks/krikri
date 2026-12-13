describe "divergence corpus" do
  it "replays 2501-aalaesar-manage-bind-nested-import" do
    expected, actual, report = divergence_transcripts(2501, "aalaesar-manage-bind-nested-import")
    assert_equal(expected, actual, report)
  end
end
