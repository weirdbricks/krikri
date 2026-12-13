describe "divergence corpus" do
  it "replays 2398-primexz-set-permissions-node-exporter" do
    expected, actual, report = divergence_transcripts(2398, "primexz-set-permissions-node-exporter")
    assert_equal(expected, actual, report)
  end
end
