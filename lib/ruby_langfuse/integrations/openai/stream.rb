# frozen_string_literal: true

module RubyLangfuse
  module Integrations
    module OpenAI
      # Records a stream as it is read. The caller keeps the stream that the openai gem made: only the enumerator that
      # all of its methods read is replaced, as BaseStream#observe of the gem does.
      #
      # @api private
      class Stream
        class << self
          # So that the warning about the shape of the streams is logged once in the process.
          attr_accessor :warned
        end

        def initialize(call, accumulator)
          @call = call
          @accumulator = accumulator
          @started = false
        end

        def follow(stream)
          source = stream.instance_variable_get(:@iterator)
          if replaceable?(source)
            stream.instance_variable_set(:@iterator, traced(source))
          else
            give_up(stream)
          end
        end

        private

        # The parts of the openai gem that are used here are not part of its API.
        def replaceable?(source)
          source.is_a?(Enumerator) && defined?(::OpenAI::Internal::Util) &&
            %i[fused_enum close_fused!].all? { |name| ::OpenAI::Internal::Util.respond_to?(name) }
        end

        def give_up(stream)
          unless Stream.warned
            Stream.warned = true
            @call.logger.warn("The answer of #{stream.class} cannot be recorded with this version of the openai gem")
          end
          @call.finish({})
        end

        # The block of fused_enum runs when the stream was read to its end, failed or was closed.
        def traced(source)
          events = Enumerator.new { |yielder| pass_on(source, yielder) }
          ::OpenAI::Internal::Util.fused_enum(events) do
            @call.finish(@call.safely { @accumulator.response })
            ::OpenAI::Internal::Util.close_fused!(source)
          end
        end

        def pass_on(source, yielder)
          handing_over = false
          source.each do |event|
            record(event)
            handing_over = true
            yielder << event
            handing_over = false
          end
        rescue Exception => e # rubocop:disable Lint/RescueException
          # An exception of the block of the caller is not one of the request.
          @call.fail_with(e) unless handing_over
          raise
        end

        def record(event)
          @call.safely do
            @accumulator.add(event)
            next if @started || !@accumulator.content?(event)

            @started = true
            @call.first_token
          end
        end
      end
    end
  end
end
