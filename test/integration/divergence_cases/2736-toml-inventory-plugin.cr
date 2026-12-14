describe "divergence corpus" do
  it "replays 2736-toml-inventory-plugin" do
    expected, actual, report = divergence_transcripts(2736, "toml-inventory-plugin")
    assert_equal(expected, actual, report)
  end
end
