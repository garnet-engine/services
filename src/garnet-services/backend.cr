require "./types"
require "./manifest"

module Garnet::Services
  # Provider contract implemented by `MockBackend`, `garnet-steam`,
  # `garnet-game-center`, `garnet-play-games`, and private console backends.
  abstract class Backend
    abstract def provider_name : String
    abstract def capabilities : Capabilities

    # Pumps provider callbacks on the main World thread and returns any newly
    # queued lifecycle/overlay/invite/unlock events.
    abstract def tick(dt : Float32) : Nil
    abstract def drain_events : Array(ServiceEvent)

    abstract def local_users : Array(LocalUser)

    def primary_user : LocalUser?
      local_users.first?
    end

    abstract def sign_in(user_index : Int32 = 0) : ServiceRequest(LocalUser)

    abstract def unlock_achievement(native_id : String, user : LocalUser? = nil) : ServiceRequest(Bool)
    abstract def set_achievement_progress(native_id : String, percent : Float32, user : LocalUser? = nil) : ServiceRequest(Bool)
    abstract def increment_stat(native_id : String, delta : Int64, user : LocalUser? = nil) : ServiceRequest(Int64)
    abstract def query_achievements(user : LocalUser? = nil) : ServiceRequest(Array(AchievementState))

    abstract def submit_score(native_board : String, score : Int64, context : Bytes? = nil, user : LocalUser? = nil) : ServiceRequest(Bool)
    abstract def fetch_scores(native_board : String, scope : LeaderboardScope = LeaderboardScope::Global,
                              range_start : Int32 = 1, range_count : Int32 = 25,
                              user : LocalUser? = nil) : ServiceRequest(Array(LeaderboardEntry))

    abstract def cloud_write(slot : String, data : Bytes, user : LocalUser? = nil) : ServiceRequest(SaveSlotInfo)
    abstract def cloud_read(slot : String, user : LocalUser? = nil) : ServiceRequest(Bytes)
    abstract def cloud_delete(slot : String, user : LocalUser? = nil) : ServiceRequest(Bool)
    abstract def cloud_list(user : LocalUser? = nil) : ServiceRequest(Array(SaveSlotInfo))

    abstract def set_presence(key : String, tokens : Hash(String, String) = {} of String => String, user : LocalUser? = nil) : Nil
    abstract def clear_presence(user : LocalUser? = nil) : Nil

    abstract def owns_entitlement?(native_id : String, user : LocalUser? = nil) : Bool
    abstract def request_text_input(options : TextInputOptions = TextInputOptions.new, user : LocalUser? = nil) : ServiceRequest(TextInputResult)
    abstract def filter_text(text : String, user : LocalUser? = nil) : String

    def close : Nil
    end
  end

  # High-level game-facing facade combining a concrete `Backend` with a
  # `ServiceManifest` for canonical ID translation and capability gating.
  class Client
    getter backend : Backend
    getter manifest : ServiceManifest

    def initialize(@backend : Backend, @manifest : ServiceManifest = ServiceManifest.new)
    end

    def provider_name : String
      @backend.provider_name
    end

    def capabilities : Capabilities
      @backend.capabilities
    end

    def tick(dt : Float32) : Nil
      @backend.tick(dt)
    end

    def drain_events : Array(ServiceEvent)
      provider = @backend.provider_name
      @backend.drain_events.map do |event|
        case event
        when AchievementUnlocked
          AchievementUnlocked.new(@manifest.canonical_achievement(event.id, provider), event.user)
        else
          event
        end
      end
    end

    def local_users : Array(LocalUser)
      @backend.local_users
    end

    def primary_user : LocalUser?
      @backend.primary_user
    end

    def sign_in(user_index : Int32 = 0) : ServiceRequest(LocalUser)
      @backend.sign_in(user_index)
    end

    def unlock_achievement(canonical_id : String, *, user : LocalUser? = nil) : ServiceRequest(Bool)
      return ServiceRequest(Bool).completed(false) unless capabilities.achievements?
      native_id = @manifest.resolve_achievement(canonical_id, @backend.provider_name)
      @backend.unlock_achievement(native_id, user)
    end

    def set_achievement_progress(canonical_id : String, percent : Float32, *, user : LocalUser? = nil) : ServiceRequest(Bool)
      return ServiceRequest(Bool).completed(false) unless capabilities.achievements?
      native_id = @manifest.resolve_achievement(canonical_id, @backend.provider_name)
      @backend.set_achievement_progress(native_id, percent.clamp(0_f32, 100_f32), user)
    end

    def increment_stat(canonical_id : String, delta : Int64 = 1_i64, *, user : LocalUser? = nil) : ServiceRequest(Int64)
      return ServiceRequest(Int64).failed(:unsupported, "Stats unsupported on #{provider_name}") unless capabilities.stats?
      native_id = @manifest.resolve_stat(canonical_id, @backend.provider_name)
      @backend.increment_stat(native_id, delta, user)
    end

    def query_achievements(*, user : LocalUser? = nil) : ServiceRequest(Array(AchievementState))
      return ServiceRequest(Array(AchievementState)).completed([] of AchievementState) unless capabilities.achievements?
      req = @backend.query_achievements(user)
      return req unless req.completed?
      provider = @backend.provider_name
      mapped = req.value!.map do |state|
        AchievementState.new(@manifest.canonical_achievement(state.id, provider), state.unlocked?, state.progress, state.unlocked_at)
      end
      ServiceRequest(Array(AchievementState)).completed(mapped)
    end

    def submit_score(canonical_board : String, score : Int64, *, context : Bytes? = nil, user : LocalUser? = nil) : ServiceRequest(Bool)
      return ServiceRequest(Bool).completed(false) unless capabilities.leaderboards?
      native = @manifest.resolve_leaderboard(canonical_board, @backend.provider_name)
      @backend.submit_score(native, score, context, user)
    end

    def fetch_scores(canonical_board : String, *, scope : LeaderboardScope = LeaderboardScope::Global,
                     range_start : Int32 = 1, range_count : Int32 = 25,
                     user : LocalUser? = nil) : ServiceRequest(Array(LeaderboardEntry))
      return ServiceRequest(Array(LeaderboardEntry)).completed([] of LeaderboardEntry) unless capabilities.leaderboards?
      native = @manifest.resolve_leaderboard(canonical_board, @backend.provider_name)
      @backend.fetch_scores(native, scope, range_start, range_count, user)
    end

    def cloud_write(slot : String, data : Bytes, *, user : LocalUser? = nil) : ServiceRequest(SaveSlotInfo)
      return ServiceRequest(SaveSlotInfo).failed(:unsupported, "Cloud storage unsupported on #{provider_name}") unless capabilities.cloud_storage?
      @backend.cloud_write(slot, data, user)
    end

    def cloud_read(slot : String, *, user : LocalUser? = nil) : ServiceRequest(Bytes)
      return ServiceRequest(Bytes).failed(:unsupported, "Cloud storage unsupported on #{provider_name}") unless capabilities.cloud_storage?
      @backend.cloud_read(slot, user)
    end

    def cloud_delete(slot : String, *, user : LocalUser? = nil) : ServiceRequest(Bool)
      return ServiceRequest(Bool).failed(:unsupported, "Cloud storage unsupported on #{provider_name}") unless capabilities.cloud_storage?
      @backend.cloud_delete(slot, user)
    end

    def cloud_list(*, user : LocalUser? = nil) : ServiceRequest(Array(SaveSlotInfo))
      return ServiceRequest(Array(SaveSlotInfo)).completed([] of SaveSlotInfo) unless capabilities.cloud_storage?
      @backend.cloud_list(user)
    end

    def set_presence(key : String, tokens : Hash(String, String) = {} of String => String, *, user : LocalUser? = nil) : Nil
      return unless capabilities.rich_presence?
      @backend.set_presence(key, tokens, user)
    end

    def clear_presence(*, user : LocalUser? = nil) : Nil
      return unless capabilities.rich_presence?
      @backend.clear_presence(user)
    end

    def owns_entitlement?(canonical_id : String, *, user : LocalUser? = nil) : Bool
      return false unless capabilities.entitlements?
      native = @manifest.resolve_entitlement(canonical_id, @backend.provider_name)
      @backend.owns_entitlement?(native, user)
    end

    def request_text_input(options : TextInputOptions = TextInputOptions.new, *, user : LocalUser? = nil) : ServiceRequest(TextInputResult)
      return ServiceRequest(TextInputResult).failed(:unsupported, "Virtual keyboard unsupported on #{provider_name}") unless capabilities.virtual_keyboard?
      @backend.request_text_input(options, user)
    end

    def filter_text(text : String, *, user : LocalUser? = nil) : String
      return text unless capabilities.text_filter?
      @backend.filter_text(text, user)
    end

    def close : Nil
      @backend.close
    end
  end
end
