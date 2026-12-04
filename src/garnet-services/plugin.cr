require "garnet-ecs"
require "./backend"

module Garnet::Services
  # ECS plugin registering a `Services::Client` resource and pumping backend
  # callbacks in `PreUpdate`, emitting service events onto the `Garnet::World`.
  class Plugin
    include Garnet::Plugin

    getter client : Client

    def initialize(@client : Client)
    end

    def build(world : Garnet::World) : Nil
      client = @client
      world.add_resource(client)
      world.schedule.add(Garnet::Schedule::Phase::Input, name: "services.tick") do |target, delta|
        client.tick(delta)
        client.drain_events.each do |event|
          emit_event(target, event)
        end
      end
    end

    private def emit_event(world : Garnet::World, event : ServiceEvent) : Nil
      case event
      in OverlayToggled      then world.emit(event)
      in LifecycleChanged    then world.emit(event)
      in UserChanged         then world.emit(event)
      in InviteReceived      then world.emit(event)
      in AchievementUnlocked then world.emit(event)
      end
    end
  end
end
