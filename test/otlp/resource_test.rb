require_relative "../test_helper"
require_relative "../forked_child_helper"

module SemanticLogger
  module Otlp
    class ResourceTest < Minitest::Test
      describe Resource do
        include ForkedChildHelper

        let(:env) { {} }
        let(:otel) do
          Environment.new(SemanticLogger::Processor.logger, Signal::LOGS).tap do |otel|
            env_vars = env
            otel.define_singleton_method(:value) { |name| env_vars[name] }
          end
        end
        let(:defaults) { {application: "default_app", host: "default_host", environment: nil} }

        def resource(**args)
          Resource.new(otel: otel, defaults: defaults, **args)
        end

        it "names the defaults, leaving out a nil environment" do
          assert_equal({"service.name" => "default_app", "host.name" => "default_host"},
                       resource.attributes.except(*Resource::SDK.keys))
        end

        it "says that Semantic Logger sent it, unless given otherwise" do
          env["OTEL_RESOURCE_ATTRIBUTES"] = "telemetry.sdk.version=1"

          assert_equal "SemanticLogger", resource.attributes["telemetry.sdk.name"]
          assert_equal "ruby", resource.attributes["telemetry.sdk.language"]
          assert_equal "1", resource.attributes["telemetry.sdk.version"]
          assert_equal "x", resource(attributes: {"telemetry.sdk.version": "x"}).attributes["telemetry.sdk.version"]
        end

        it "lets OTEL_RESOURCE_ATTRIBUTES replace the defaults" do
          env["OTEL_RESOURCE_ATTRIBUTES"] = "service.name=from_env,team=core"

          assert_equal "from_env", resource.attributes["service.name"]
          assert_equal "core", resource.attributes["team"]
        end

        it "lets the values given, and OTEL_SERVICE_NAME, replace the environment's attributes" do
          env["OTEL_RESOURCE_ATTRIBUTES"] = "service.name=from_env,host.name=env_host"
          env["OTEL_SERVICE_NAME"]        = "service"

          attributes = resource(given: {host: "given_host", environment: "production"}).attributes

          assert_equal "service", attributes["service.name"]
          assert_equal "given_host", attributes["host.name"]
          assert_equal "production", attributes["deployment.environment.name"]
        end

        it "prefers an application given to OTEL_SERVICE_NAME" do
          env["OTEL_SERVICE_NAME"] = "service"

          assert_equal "given", resource(given: {application: "given"}).attributes["service.name"]
        end

        it "lets the attributes given replace all the others" do
          attributes = resource(given: {application: "given"}, attributes: {"service.name": "extra", v: 1}).attributes

          assert_equal "extra", attributes["service.name"]
          assert_equal 1, attributes["v"]
        end

        it "leaves out the process.pid of OTEL_RESOURCE_ATTRIBUTES, with a warning" do
          env["OTEL_RESOURCE_ATTRIBUTES"] = "process.pid=1"
          logger = Minitest::Mock.new
          logger.expect(:warn, nil, [/process.pid/])

          refute resource(logger: logger).attributes.key?("process.pid")
          logger.verify
        end

        it "adds the pid of the process to its process attributes, unless given one" do
          assert_equal ::Process.pid, resource.process_attributes["process.pid"]
          assert_equal 42, resource(attributes: {"process.pid" => 42}).process_attributes["process.pid"]
          refute resource.attributes.key?("process.pid")
        end

        describe "service.instance.id" do
          # Returns the service.instance.id that the resource sends in a forked child, and its warnings there.
          def sent_in_forked_child(resource, warnings)
            in_forked_child do
              yield if block_given?
              id = Array.new(2) { resource.process_attributes["service.instance.id"] }.uniq

              (id + [warnings.size]).join(",")
            end
          end

          let(:warnings) { [] }
          let(:logger) do
            messages = warnings
            Object.new.tap { |logger| logger.define_singleton_method(:warn) { |message| messages << message } }
          end

          it "is that of the process" do
            assert_equal InstanceId.current, resource.process_attributes["service.instance.id"]
            refute resource.attributes.key?("service.instance.id")
          end

          it "is that of each forked child, without a warning" do
            id, warned = sent_in_forked_child(resource(logger: logger), warnings).split(",")

            refute_equal InstanceId.current, id
            assert_equal "0", warned
          end

          it "is kept when given, without a warning in the process that it was given to" do
            given = resource(attributes: {"service.instance.id": "web-1"}, logger: logger)

            assert_equal "web-1", given.process_attributes["service.instance.id"]
            assert_empty warnings
          end

          it "is kept in a forked child when given, with one warning" do
            given = resource(attributes: {"service.instance.id" => "web-1"}, logger: logger)

            assert_equal "web-1,1", sent_in_forked_child(given, warnings)
          end

          it "is kept in a forked child when in OTEL_RESOURCE_ATTRIBUTES, with one warning" do
            env["OTEL_RESOURCE_ATTRIBUTES"] = "service.instance.id=pod-1"

            assert_equal "pod-1,1", sent_in_forked_child(resource(logger: logger), warnings)
          end

          it "is kept when given, without a warning, in a process started by Process.daemon" do
            given  = resource(attributes: {"service.instance.id" => "web-1"}, logger: logger)
            origin = CoreExt::Process.origin
            sent   = sent_in_forked_child(given, warnings) { CoreExt::Process.daemonized(origin) }

            assert_equal "web-1,0", sent
          end

          it "is kept when given, with one warning, in a forked child that then calls Process.daemon" do
            given = resource(attributes: {"service.instance.id" => "web-1"}, logger: logger)
            sent  = sent_in_forked_child(given, warnings) do
              CoreExt::Process.daemonized(CoreExt::Process.origin)
            end

            assert_equal "web-1,1", sent
          end

          it "is that of the process when the one given is nil or blank" do
            env["OTEL_RESOURCE_ATTRIBUTES"] = "service.instance.id="

            assert_equal InstanceId.current, resource.process_attributes["service.instance.id"]
            [nil, "", " "].each do |blank|
              given = resource(attributes: {"service.instance.id": blank})

              assert_equal InstanceId.current, given.process_attributes["service.instance.id"]
            end
          end

          it "is that of OTEL_RESOURCE_ATTRIBUTES when the one given is blank" do
            env["OTEL_RESOURCE_ATTRIBUTES"] = "service.instance.id=pod-1"
            given                           = resource(attributes: {"service.instance.id" => nil})

            assert_equal "pod-1", given.process_attributes["service.instance.id"]
          end

          it "warns when it was given in another process than this one, even when built in this one" do
            in_forked_child do
              resource(attributes: {"service.instance.id" => "web-1"}, logger: logger, origin: Object.new).
                process_attributes

              assert_equal 1, warnings.size
              ""
            end
          end

          it "does not warn about one of the environment read in this process, whoever gave the attributes" do
            in_forked_child do
              env["OTEL_RESOURCE_ATTRIBUTES"] = "service.instance.id=worker-1"
              sent = resource(attributes: {"team" => "core"}, logger: logger, origin: Object.new).
                     process_attributes

              assert_equal "worker-1", sent["service.instance.id"]
              assert_empty warnings
              ""
            end
          end
        end

        it "is frozen" do
          assert_predicate resource.attributes, :frozen?
        end
      end
    end
  end
end
