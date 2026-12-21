describe "divergence corpus" do
  it "replays 3168-virtualbox-dynamic-subscript-default" do
    expected, actual, report = divergence_transcripts(3168, "virtualbox-dynamic-subscript-default")
    assert_equal(expected, actual, report)
  end
end
