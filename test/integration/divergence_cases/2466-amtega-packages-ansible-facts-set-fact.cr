describe "divergence corpus" do
  it "replays 2466-amtega-packages-ansible-facts-set-fact" do
    expected, actual, report = divergence_transcripts(2466, "amtega-packages-ansible-facts-set-fact")
    assert_equal(expected, actual, report)
  end
end
