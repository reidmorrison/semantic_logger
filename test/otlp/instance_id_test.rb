require_relative "../test_helper"
require_relative "../forked_child_helper"
require_relative "../signal_trap_helper"

module SemanticLogger
  module Otlp
    class InstanceIdTest < Minitest::Test
      UUID_V4 = /\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/

      describe InstanceId do
        include ForkedChildHelper
        include SignalTrapHelper

        it "is a random UUID, the same for the life of the process" do
          id = InstanceId.current

          assert_match UUID_V4, id
          assert_predicate id, :frozen?
          assert_same id, InstanceId.current
        end

        it "is a new one in a forked child, on which its threads agree" do
          parent = InstanceId.current
          ids    = in_forked_child do
            Array.new(10) { Thread.new { InstanceId.current } }.map(&:value).uniq.join(",")
          end

          assert_match UUID_V4, ids
          refute_equal parent, ids
          assert_equal parent, InstanceId.current
        end

        it "is a new one in each forked child" do
          refute_equal(in_forked_child { InstanceId.current }, in_forked_child { InstanceId.current })
        end

        it "is a new one in a signal trap of a forked child" do
          id = in_forked_child do
            in_trap = in_signal_trap { InstanceId.current }

            assert_equal in_trap, InstanceId.current
            in_trap
          end

          assert_match UUID_V4, id
          refute_equal InstanceId.current, id
        end

        it "is kept by a process started by Process.daemon" do
          origin = SemanticLogger::CoreExt::Process.origin
          id     = in_forked_child do
            SemanticLogger::CoreExt::Process.daemonized(origin)
            InstanceId.current
          end

          assert_equal InstanceId.current, id
        end

        it "is a new one in a forked child that then calls Process.daemon, before it used its id" do
          parent = InstanceId.current
          id     = in_forked_child do
            # As Process.daemon does, after it forks once more.
            SemanticLogger::CoreExt::Process.daemonized(SemanticLogger::CoreExt::Process.origin)
            InstanceId.current
          end

          assert_match UUID_V4, id
          refute_equal parent, id
        end

        it "reports once that it shares an id, also once a process that reported it calls Process.daemon" do
          warned = in_forked_child do
            count  = 0
            logger = Object.new
            logger.define_singleton_method(:warn) { |_message| count += 1 }
            InstanceId.report_shared(logger)
            origin = SemanticLogger::CoreExt::Process.origin
            ::Process.stub(:pid, ::Process.pid + 1) do
              SemanticLogger::CoreExt::Process.daemonized(origin)
              InstanceId.report_shared(logger)
            end
            count.to_s
          end

          assert_equal "1", warned
        end

        it "reports once in each process that it shares an id" do
          output = in_forked_child do
            messages = []
            logger   = Object.new
            logger.define_singleton_method(:warn) { |message| messages << message }
            InstanceId.report_shared(nil)
            2.times { InstanceId.report_shared(logger) }
            messages.join("\n")
          end

          assert_equal 1, output.lines.size
          assert_includes output, "service.instance.id"
        end
      end
    end
  end
end
