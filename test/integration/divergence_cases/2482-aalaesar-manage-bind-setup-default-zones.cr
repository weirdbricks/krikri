describe "divergence corpus" do
  it "replays 2482-aalaesar-manage-bind-setup-default-zones" do
    expected, actual, report = divergence_transcripts(2482, "aalaesar-manage-bind-setup-default-zones")
    assert_equal(expected, actual, report)
  end
end
