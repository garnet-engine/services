require "./backend"

module Garnet::Services
  # Deterministic in-memory `Backend` for headless tests, local development,
  # and CI. Supports multi-user isolation, quota-bounded cloud saves,
  # leaderboards, presence, entitlements, profanity filtering, and simulated
  # overlay/lifecycle/invite events.
  class MockBackend < Backend
    private class UserStore
      getter achievements = {} of String => AchievementState
      getter stats = {} of String => Int64
      getter saves = {} of String => Tuple(Bytes, Time)
      getter entitlements = Set(String).new
      property presence : Tuple(String, Hash(String, String))? = nil
    end

    getter provider_name : String
    getter capabilities : Capabilities
    getter cloud_quota_bytes : Int64
    getter events = [] of ServiceEvent
    property blocked_words = ["badword", "profanity"]
    property next_text_input : TextInputResult? = nil

    @users = [] of LocalUser
    @stores = {} of String => UserStore
    @boards = {} of String => Hash(String, Tuple(UserId, String, Int64, Bytes?))
    @friends = Set(String).new

    def initialize(
      @provider_name : String = "mock",
      @capabilities : Capabilities = Capabilities.all,
      @cloud_quota_bytes : Int64 = 16_i64 * 1024 * 1024,
      default_user : Bool = true,
    )
      add_user(LocalUser.new(0, UserId.new(@provider_name, "1001"), "Player1", true, 0)) if default_user
    end

    def add_user(user : LocalUser) : self
      @users.reject! { |existing| existing.index == user.index }
      @users << user
      @users.sort_by!(&.index)
      @stores[user.id.to_s] ||= UserStore.new
      @events << UserChanged.new(user)
      self
    end

    def add_friend(user_id : UserId) : self
      @friends << user_id.to_s
      self
    end

    def grant_entitlement(native_id : String, user : LocalUser? = nil) : self
      store_for(user).entitlements << native_id
      self
    end

    def presence_for(user : LocalUser? = nil) : Tuple(String, Hash(String, String))?
      store_for(user).presence
    end

    def simulate_overlay(active : Bool) : Nil
      @events << OverlayToggled.new(active)
    end

    def simulate_lifecycle(state : LifecycleState) : Nil
      @events << LifecycleChanged.new(state)
    end

    def simulate_invite(lobby_id : String, from_user : UserId) : Nil
      @events << InviteReceived.new(lobby_id, from_user)
    end

    def tick(dt : Float32) : Nil
      _ = dt
    end

    def drain_events : Array(ServiceEvent)
      drained = @events.dup
      @events.clear
      drained
    end

    def local_users : Array(LocalUser)
      @users.dup
    end

    def sign_in(user_index : Int32 = 0) : ServiceRequest(LocalUser)
      if existing = @users.find { |user| user.index == user_index }
        return ServiceRequest(LocalUser).completed(existing)
      end
      user = LocalUser.new(user_index, UserId.new(@provider_name, "#{1001 + user_index}"), "Player#{user_index + 1}", true, user_index)
      add_user(user)
      ServiceRequest(LocalUser).completed(user)
    end

    def unlock_achievement(native_id : String, user : LocalUser? = nil) : ServiceRequest(Bool)
      resolved = resolve_user(user)
      store = store_for(resolved)
      if store.achievements[native_id]?.try(&.unlocked?)
        return ServiceRequest(Bool).completed(true)
      end
      store.achievements[native_id] = AchievementState.new(native_id, true, 100_f32, Time.utc)
      @events << AchievementUnlocked.new(native_id, resolved)
      ServiceRequest(Bool).completed(true)
    end

    def set_achievement_progress(native_id : String, percent : Float32, user : LocalUser? = nil) : ServiceRequest(Bool)
      clamped = percent.clamp(0_f32, 100_f32)
      return unlock_achievement(native_id, user) if clamped >= 100_f32
      resolved = resolve_user(user)
      store = store_for(resolved)
      existing = store.achievements[native_id]?
      return ServiceRequest(Bool).completed(true) if existing && existing.unlocked?
      store.achievements[native_id] = AchievementState.new(native_id, false, clamped, nil)
      ServiceRequest(Bool).completed(true)
    end

    def increment_stat(native_id : String, delta : Int64, user : LocalUser? = nil) : ServiceRequest(Int64)
      store = store_for(user)
      updated = store.stats.fetch(native_id, 0_i64) + delta
      store.stats[native_id] = updated
      ServiceRequest(Int64).completed(updated)
    end

    def query_achievements(user : LocalUser? = nil) : ServiceRequest(Array(AchievementState))
      ServiceRequest(Array(AchievementState)).completed(store_for(user).achievements.values.sort_by!(&.id))
    end

    def submit_score(native_board : String, score : Int64, context : Bytes? = nil, user : LocalUser? = nil) : ServiceRequest(Bool)
      resolved = resolve_user(user)
      board = (@boards[native_board] ||= {} of String => Tuple(UserId, String, Int64, Bytes?))
      key = resolved.id.to_s
      if existing = board[key]?
        return ServiceRequest(Bool).completed(true) if existing[2] >= score
      end
      board[key] = {resolved.id, resolved.display_name, score, context.try(&.dup)}
      ServiceRequest(Bool).completed(true)
    end

    def fetch_scores(native_board : String, scope : LeaderboardScope = LeaderboardScope::Global,
                     range_start : Int32 = 1, range_count : Int32 = 25,
                     user : LocalUser? = nil) : ServiceRequest(Array(LeaderboardEntry))
      resolved = resolve_user(user)
      board = @boards[native_board]? || return ServiceRequest(Array(LeaderboardEntry)).completed([] of LeaderboardEntry)
      rows = board.values.sort_by! { |entry| -entry[2] }
      if scope.friends?
        rows = rows.select { |entry| entry[0] == resolved.id || @friends.includes?(entry[0].to_s) }
      end
      ranked = rows.map_with_index { |entry, idx| LeaderboardEntry.new(idx + 1, entry[0], entry[1], entry[2], entry[3]) }
      slice = slice_leaderboard(ranked, scope, range_start, range_count, resolved.id)
      ServiceRequest(Array(LeaderboardEntry)).completed(slice)
    end

    def cloud_write(slot : String, data : Bytes, user : LocalUser? = nil) : ServiceRequest(SaveSlotInfo)
      store = store_for(user)
      other_bytes = store.saves.sum(0_i64) { |key, pair| key == slot ? 0_i64 : pair[0].size.to_i64 }
      if other_bytes + data.size.to_i64 > @cloud_quota_bytes
        return ServiceRequest(SaveSlotInfo).failed(:quota_exceeded, "Cloud storage quota exceeded for slot #{slot.inspect}")
      end
      now = Time.utc
      store.saves[slot] = {data.dup, now}
      ServiceRequest(SaveSlotInfo).completed(SaveSlotInfo.new(slot, data.size.to_i64, now))
    end

    def cloud_read(slot : String, user : LocalUser? = nil) : ServiceRequest(Bytes)
      if pair = store_for(user).saves[slot]?
        ServiceRequest(Bytes).completed(pair[0].dup)
      else
        ServiceRequest(Bytes).failed(:not_found, "Save slot #{slot.inspect} not found")
      end
    end

    def cloud_delete(slot : String, user : LocalUser? = nil) : ServiceRequest(Bool)
      ServiceRequest(Bool).completed(!store_for(user).saves.delete(slot).nil?)
    end

    def cloud_list(user : LocalUser? = nil) : ServiceRequest(Array(SaveSlotInfo))
      list = store_for(user).saves.map { |slot, pair| SaveSlotInfo.new(slot, pair[0].size.to_i64, pair[1]) }
      ServiceRequest(Array(SaveSlotInfo)).completed(list.sort_by(&.slot))
    end

    def set_presence(key : String, tokens : Hash(String, String) = {} of String => String, user : LocalUser? = nil) : Nil
      store_for(user).presence = {key, tokens.dup}
    end

    def clear_presence(user : LocalUser? = nil) : Nil
      store_for(user).presence = nil
    end

    def owns_entitlement?(native_id : String, user : LocalUser? = nil) : Bool
      store_for(user).entitlements.includes?(native_id)
    end

    def request_text_input(options : TextInputOptions = TextInputOptions.new, user : LocalUser? = nil) : ServiceRequest(TextInputResult)
      _ = user
      result = @next_text_input || TextInputResult.new(true, options.initial[0, {options.initial.size, options.max_length}.min])
      ServiceRequest(TextInputResult).completed(result)
    end

    def filter_text(text : String, user : LocalUser? = nil) : String
      _ = user
      filtered = text
      @blocked_words.each do |word|
        filtered = filtered.gsub(/#{Regex.escape(word)}/i) { |match| "*" * match.size }
      end
      filtered
    end

    private def resolve_user(user : LocalUser?) : LocalUser
      user || primary_user || raise ServiceError.new(:not_signed_in, "No signed-in local user")
    end

    private def store_for(user : LocalUser?) : UserStore
      resolved = resolve_user(user)
      @stores[resolved.id.to_s] ||= UserStore.new
    end

    private def slice_leaderboard(ranked : Array(LeaderboardEntry), scope : LeaderboardScope,
                                  range_start : Int32, range_count : Int32, self_id : UserId) : Array(LeaderboardEntry)
      return [] of LeaderboardEntry if ranked.empty? || range_count <= 0
      if scope.around_user?
        idx = ranked.index { |entry| entry.user_id == self_id } || 0
        start = {idx - range_count // 2, 0}.max
        ranked[start, range_count]
      else
        start = {range_start - 1, 0}.max
        start < ranked.size ? ranked[start, range_count] : [] of LeaderboardEntry
      end
    end
  end
end
