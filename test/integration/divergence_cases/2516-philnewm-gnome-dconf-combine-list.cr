describe "divergence corpus" do
  it "replays 2516-philnewm-gnome-dconf-combine-list" do
    expected, actual, report = divergence_transcripts(2516, "philnewm-gnome-dconf-combine-list")
    assert_equal(expected, actual, report)
  end
end
