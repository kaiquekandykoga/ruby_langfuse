# frozen_string_literal: true

require_relative "operations"

module RubyLangfuse
  module Integrations
    module OpenAI
      # Puts the events of a stream together into what a response without streaming has.
      #
      # @api private
      module Accumulators
        # The chunks of chat completions.
        class Chat
          def initialize
            @messages = {}
            @model = @usage = nil
          end

          # @return [Boolean] whether the event holds a part of the answer, to tell when the first one arrived
          def content?(event)
            chunk_of(event)[:choices].to_a.any? do |choice|
              delta = Operations.fields(Operations.fields(choice)[:delta])
              %i[content refusal tool_calls].any? { |key| delta[key] && !delta[key].empty? }
            end
          end

          # @param event a chunk, or an event of the stream helper, of which only the ones that hold a chunk count, as
          #   the others repeat what is in it
          def add(event)
            chunk = chunk_of(event)
            @model = chunk[:model] || @model
            @usage = chunk[:usage] || @usage
            chunk[:choices].to_a.each { |choice| add_choice(Operations.fields(choice)) }
          end

          # @return [Hash] with the keys of a chat completion
          def response
            choices = @messages.sort.map { |_, message| { message: finished(message) } }
            { model: @model, usage: @usage, choices: }
          end

          private

          def chunk_of(event)
            fields = Operations.fields(event)
            fields[:type].to_s == "chunk" ? Operations.fields(fields[:chunk]) : fields
          end

          def finished(message)
            calls = message[:tool_calls]
            calls ? message.merge(tool_calls: calls.sort.map { |_, call| call.compact }) : message
          end

          def add_choice(choice)
            message = (@messages[choice[:index] || 0] ||= { role: "assistant" })
            delta = Operations.fields(choice[:delta])
            message[:role] = delta[:role] if delta[:role]
            append(message, :content, delta[:content])
            append(message, :refusal, delta[:refusal])
            delta[:tool_calls].to_a.each { |call| add_tool_call(message, Operations.fields(call)) }
          end

          # The first delta of a call has its id and name, and the next ones more of its arguments.
          def add_tool_call(message, delta)
            call = (message[:tool_calls] ||= {})[delta[:index] || 0] ||= { id: nil, type: nil, function: {} }
            call[:id] ||= delta[:id]
            call[:type] ||= delta[:type]
            function = Operations.fields(delta[:function])
            call[:function][:name] ||= function[:name] if function[:name]
            append(call[:function], :arguments, function[:arguments])
          end

          def append(target, key, piece)
            (target[key] ||= +"") << piece if piece && !piece.empty?
          end
        end

        # The events of responses, whose last one has the whole response.
        class Responses
          FINAL_EVENTS = %w[response.completed response.incomplete response.failed].freeze

          # @return [Hash] with the keys of a response, empty when the stream did not get to its end
          attr_reader :response

          def initialize
            @response = {}
          end

          def content?(event)
            type_of(Operations.fields(event)).end_with?(".delta")
          end

          def add(event)
            event = Operations.fields(event)
            @response = Operations.fields(event[:response]) if FINAL_EVENTS.include?(type_of(event))
          end

          private

          def type_of(event)
            event[:type].to_s
          end
        end
      end
    end
  end
end
