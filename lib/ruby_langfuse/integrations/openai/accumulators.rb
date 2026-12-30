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
          # Of the response, and not of a choice.
          FIELDS = %i[id model usage service_tier system_fingerprint].freeze

          def initialize
            @messages = {}
            @finish_reasons = {}
            @fields = {}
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
            @fields.merge!(chunk.slice(*FIELDS).compact)
            chunk[:choices].to_a.each { |choice| add_choice(Operations.fields(choice)) }
          end

          # @return [Hash] with the keys of a chat completion
          def response
            choices = @messages.sort.map do |index, message|
              { message: finished(message), finish_reason: @finish_reasons[index] }
            end
            { **@fields, choices: }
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
            index = choice[:index] || 0
            message = (@messages[index] ||= { role: "assistant" })
            @finish_reasons[index] = choice[:finish_reason] if choice[:finish_reason]
            delta = Operations.fields(choice[:delta])
            message[:role] = delta[:role] if delta[:role]
            add_texts(message, delta)
            delta[:tool_calls].to_a.each { |call| add_tool_call(message, Operations.fields(call)) }
          end

          # The reasoning is not of OpenAI, but of servers that are compatible with it, and need not be a text.
          def add_texts(message, delta)
            %i[content refusal reasoning_content reasoning].each do |key|
              append(message, key, delta[key]) if delta[key].is_a?(String)
            end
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
