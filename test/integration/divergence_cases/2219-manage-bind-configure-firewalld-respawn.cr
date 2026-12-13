describe "divergence corpus" do
  it "replays 2219-manage-bind-configure-firewalld-respawn" do
    expected, actual, report = divergence_transcripts(2219, "manage-bind-configure-firewalld-respawn")
    assert_equal(expected, actual, report)
  end
end
