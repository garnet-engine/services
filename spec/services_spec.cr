require "spec"
require "../src/garnet-services"

describe "Garnet::Services core, manifest, mock backend, and ECS plugin" do
  it "maps canonical IDs via ServiceManifest and round-trips garnet-services-v1 JSON" do
    manifest = Garnet::Services::ServiceManifest.new(
      achievements: {"first_win" => {"steam" => "ACH_FIRST_WIN", "game_center" => "com.game.first_win", "psn" => "0"}},
      leaderboards: {"high_score" => {"steam" => "HIGH_SCORE", "play_games" => "CgkI123"}},
      entitlements: {"dlc_winter" => {"steam" => "123456"}}
    )
    restored = Garnet::Services::ServiceManifest.from_json(manifest.to_json)
    restored.resolve_achievement("first_win", "steam").should eq("ACH_FIRST_WIN")
    restored.resolve_achievement("first_win", "psn").should eq("0")
    restored.canonical_achievement("ACH_FIRST_WIN", "steam").should eq("first_win")
    restored.resolve_leaderboard("high_score", "play_games").should eq("CgkI123")
    restored.resolve_entitlement("dlc_winter", "steam").should eq("123456")
    # Unmapped IDs fall back to canonical ID
    restored.resolve_achievement("secret_boss", "steam").should eq("secret_boss")
  end

  it "runs achievements, stats, leaderboards, cloud saves with quota, presence, and text filtering" do
    manifest = Garnet::Services::ServiceManifest.new(
      achievements: {"first_win" => {"mock" => "MOCK_FIRST_WIN"}},
      leaderboards: {"score" => {"mock" => "BOARD_SCORE"}},
      entitlements: {"expansion" => {"mock" => "DLC_1"}}
    )
    backend = Garnet::Services::MockBackend.new(cloud_quota_bytes: 32_i64)
    backend.grant_entitlement("DLC_1")
    client = Garnet::Services::Client.new(backend, manifest)

    # Progress then unlock
    client.set_achievement_progress("first_win", 50_f32).value!.should be_true
    states = client.query_achievements.value!
    states.size.should eq(1)
    states[0].id.should eq("first_win")
    states[0].unlocked?.should be_false
    states[0].progress.should be_close(50_f32, 1e-4_f32)

    client.unlock_achievement("first_win").value!.should be_true
    client.query_achievements.value![0].unlocked?.should be_true
    client.increment_stat("wins", 3).value!.should eq(3_i64)

    # Multi-user leaderboard sorting & isolation
    p2 = client.sign_in(1).value!
    client.submit_score("score", 500_i64).value!.should be_true
    client.submit_score("score", 900_i64, user: p2).value!.should be_true
    top = client.fetch_scores("score", scope: Garnet::Services::LeaderboardScope::Global).value!
    top.size.should eq(2)
    top[0].score.should eq(900_i64)
    top[0].rank.should eq(1)
    top[1].score.should eq(500_i64)

    # Cloud saves + quota enforcement + per-user isolation
    client.cloud_write("slot0", "hello world".to_slice).completed?.should be_true
    String.new(client.cloud_read("slot0").value!).should eq("hello world")
    client.cloud_read("slot0", user: p2).failed?.should be_true # isolated per user!
    client.cloud_write("huge", Bytes.new(64)).error?.try(&.code).should eq(:quota_exceeded)
    client.cloud_delete("slot0").value!.should be_true

    # Entitlements, presence, virtual keyboard, text filter
    client.owns_entitlement?("expansion").should be_true
    client.set_presence("in_match", {"map" => "harbor"})
    backend.presence_for.should eq({"in_match", {"map" => "harbor"}})
    client.filter_text("hello badword!").should eq("hello *******!")
    client.request_text_input(Garnet::Services::TextInputOptions.new(initial: "Koa")).value!.text.should eq("Koa")
  end

  it "degrades gracefully when capabilities are absent (e.g. Switch without achievements)" do
    switch_caps = Garnet::Services::Capabilities.new(
      achievements: false, cloud_storage: true, multi_user: true, virtual_keyboard: true
    )
    backend = Garnet::Services::MockBackend.new(provider_name: "switch", capabilities: switch_caps)
    client = Garnet::Services::Client.new(backend)

    client.unlock_achievement("first_win").value!.should be_false
    client.query_achievements.value!.should be_empty
    client.increment_stat("wins").failed?.should be_true
    client.cloud_write("slot0", "ok".to_slice).completed?.should be_true
  end

  it "pumps backend events into Garnet::World via Services::Plugin" do
    manifest = Garnet::Services::ServiceManifest.new(
      achievements: {"first_win" => {"mock" => "MOCK_FIRST_WIN"}}
    )
    backend = Garnet::Services::MockBackend.new
    client = Garnet::Services::Client.new(backend, manifest)

    world = Garnet::World.new
    world.add_plugin(Garnet::Services::Plugin.new(client))

    backend.simulate_overlay(true)
    backend.simulate_lifecycle(Garnet::Services::LifecycleState::Suspended)
    client.unlock_achievement("first_win")

    overlays = [] of Bool
    states = [] of Garnet::Services::LifecycleState
    unlocked = [] of String

    world.schedule.run(Garnet::Schedule::Phase::Input, 0.016_f32)
    world.events(Garnet::Services::OverlayToggled) { |event| overlays << event.active? }
    world.events(Garnet::Services::LifecycleChanged) { |event| states << event.state }
    world.events(Garnet::Services::AchievementUnlocked) { |event| unlocked << event.id }

    overlays.should eq([true])
    states.should eq([Garnet::Services::LifecycleState::Suspended])
    unlocked.should eq(["first_win"]) # translated back to canonical ID!
  end
end
