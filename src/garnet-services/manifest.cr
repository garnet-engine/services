require "json"

module Garnet::Services
  # Maps canonical Garnet logical IDs (`"first_win"`, `"high_score"`) to
  # provider-specific native IDs (`steam`, `game_center`, `play_games`,
  # `psn`, `xbox`, `switch`, etc.) via `garnet-services-v1` JSON.
  class ServiceManifest
    SCHEMA = "garnet-services-v1"

    private record Serialized,
      schema : String,
      achievements : Hash(String, Hash(String, String)) = {} of String => Hash(String, String),
      stats : Hash(String, Hash(String, String)) = {} of String => Hash(String, String),
      leaderboards : Hash(String, Hash(String, String)) = {} of String => Hash(String, String),
      entitlements : Hash(String, Hash(String, String)) = {} of String => Hash(String, String) do
      include JSON::Serializable
    end

    getter achievements : Hash(String, Hash(String, String))
    getter stats : Hash(String, Hash(String, String))
    getter leaderboards : Hash(String, Hash(String, String))
    getter entitlements : Hash(String, Hash(String, String))

    def initialize(
      @achievements = {} of String => Hash(String, String),
      @stats = {} of String => Hash(String, String),
      @leaderboards = {} of String => Hash(String, String),
      @entitlements = {} of String => Hash(String, String),
    )
    end

    def resolve_achievement(canonical_id : String, provider : String) : String
      @achievements[canonical_id]?.try(&.[provider]?) || canonical_id
    end

    def canonical_achievement(native_id : String, provider : String) : String
      @achievements.each do |canonical, mapping|
        return canonical if mapping[provider]? == native_id
      end
      native_id
    end

    def resolve_stat(canonical_id : String, provider : String) : String
      @stats[canonical_id]?.try(&.[provider]?) || canonical_id
    end

    def resolve_leaderboard(canonical_id : String, provider : String) : String
      @leaderboards[canonical_id]?.try(&.[provider]?) || canonical_id
    end

    def resolve_entitlement(canonical_id : String, provider : String) : String
      @entitlements[canonical_id]?.try(&.[provider]?) || canonical_id
    end

    def to_json(json : JSON::Builder) : Nil
      Serialized.new(SCHEMA, @achievements, @stats, @leaderboards, @entitlements).to_json(json)
    end

    def self.from_json(input : String | IO) : self
      data = Serialized.from_json(input)
      raise ArgumentError.new("Unsupported services manifest schema #{data.schema.inspect}") unless data.schema == SCHEMA
      new(data.achievements, data.stats, data.leaderboards, data.entitlements)
    end
  end
end
