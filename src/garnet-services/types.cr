require "json"

module Garnet::Services
  # Feature support bit-table reported by a platform `Backend`.
  # Games check these flags instead of branching on platform conditionals.
  struct Capabilities
    getter? achievements : Bool
    getter? stats : Bool
    getter? leaderboards : Bool
    getter? cloud_storage : Bool
    getter? rich_presence : Bool
    getter? invites : Bool
    getter? entitlements : Bool
    getter? virtual_keyboard : Bool
    getter? text_filter : Bool
    getter? multi_user : Bool
    getter? overlay : Bool

    def initialize(
      @achievements : Bool = false,
      @stats : Bool = false,
      @leaderboards : Bool = false,
      @cloud_storage : Bool = false,
      @rich_presence : Bool = false,
      @invites : Bool = false,
      @entitlements : Bool = false,
      @virtual_keyboard : Bool = false,
      @text_filter : Bool = false,
      @multi_user : Bool = false,
      @overlay : Bool = false,
    )
    end

    def self.all : self
      new(
        achievements: true, stats: true, leaderboards: true, cloud_storage: true,
        rich_presence: true, invites: true, entitlements: true, virtual_keyboard: true,
        text_filter: true, multi_user: true, overlay: true
      )
    end
  end

  # Opaque platform-scoped player identifier (`"steam:7656119..."`, `"game_center:G:123"`, etc.).
  struct UserId
    include JSON::Serializable

    getter provider : String
    getter raw_id : String

    def initialize(@provider : String, @raw_id : String)
      raise ArgumentError.new("UserId provider cannot be empty") if @provider.empty?
      raise ArgumentError.new("UserId raw_id cannot be empty") if @raw_id.empty?
    end

    def to_s(io : IO) : Nil
      io << @provider << ':' << @raw_id
    end
  end

  # Active local player slot (supports console multi-user sign-in & controller binding).
  struct LocalUser
    getter index : Int32
    getter id : UserId
    getter display_name : String
    getter? signed_in : Bool
    getter controller_index : Int32?

    def initialize(@index : Int32, @id : UserId, @display_name : String,
                   @signed_in : Bool = true, @controller_index : Int32? = nil)
    end
  end

  # Progress and unlock state for one achievement.
  record AchievementState,
    id : String,
    unlocked : Bool = false,
    progress : Float32 = 0_f32,
    unlocked_at : Time? = nil do
    def unlocked? : Bool
      @unlocked
    end
  end

  # Scope for querying leaderboard entries.
  enum LeaderboardScope
    Global
    Friends
    AroundUser
  end

  # Single ranked entry returned by a leaderboard fetch.
  record LeaderboardEntry,
    rank : Int32,
    user_id : UserId,
    display_name : String,
    score : Int64,
    context : Bytes? = nil

  # Metadata for one save slot in `CloudStorage` / console save container.
  record SaveSlotInfo,
    slot : String,
    size_bytes : Int64,
    updated_at : Time

  # Conflict resolution strategy when local and cloud save timestamps diverge.
  enum ConflictPolicy
    PreferNewest
    PreferLocal
    PreferRemote
  end

  # Configuration for platform virtual keyboard / OS text-entry applet.
  record TextInputOptions,
    prompt : String = "",
    initial : String = "",
    max_length : Int32 = 256,
    multiline : Bool = false,
    password : Bool = false

  # Outcome of a virtual keyboard request.
  record TextInputResult,
    submitted : Bool,
    text : String do
    def submitted? : Bool
      @submitted
    end
  end

  # System lifecycle / resource constraint state (especially important on consoles & mobile).
  enum LifecycleState
    Active
    Constrained
    Suspended
  end

  # Structured error returned by failed `ServiceRequest`s.
  class ServiceError < Exception
    getter code : Symbol

    def initialize(@code : Symbol, message : String)
      super(message)
    end
  end

  # Service events drained during `Backend#tick` and emitted to `Garnet::World` by `Services::Plugin`.
  record OverlayToggled, active : Bool do
    def active? : Bool
      @active
    end
  end

  record LifecycleChanged, state : LifecycleState
  record UserChanged, user : LocalUser
  record InviteReceived, lobby_id : String, from_user : UserId
  record AchievementUnlocked, id : String, user : LocalUser

  alias ServiceEvent = OverlayToggled | LifecycleChanged | UserChanged | InviteReceived | AchievementUnlocked

  # Asynchronous handle returned by platform service operations.
  class ServiceRequest(T)
    enum Status
      Pending
      Completed
      Failed
    end

    getter status : Status = Status::Pending
    @value : T? = nil
    @error : ServiceError? = nil

    def self.completed(value : T) : self
      req = new
      req.resolve(value)
      req
    end

    def self.failed(code : Symbol, message : String) : self
      req = new
      req.reject(ServiceError.new(code, message))
      req
    end

    def pending? : Bool
      @status.pending?
    end

    def completed? : Bool
      @status.completed?
    end

    def failed? : Bool
      @status.failed?
    end

    def value? : T?
      @value if @status.completed?
    end

    def value! : T
      raise(@error || ServiceError.new(:pending, "ServiceRequest is not completed")) unless @status.completed?
      @value.as(T)
    end

    def error? : ServiceError?
      @error
    end

    def resolve(value : T) : Nil
      return unless @status.pending?
      @value = value
      @status = Status::Completed
    end

    def reject(error : ServiceError) : Nil
      return unless @status.pending?
      @error = error
      @status = Status::Failed
    end
  end
end
