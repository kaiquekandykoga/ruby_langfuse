# frozen_string_literal: true

require_relative "../chat_prompt"
require_relative "../errors"
require_relative "../prompt"
require_relative "../text_prompt"

module RubyLangfuse
  class Client
    # The methods of {Client} for prompt management.
    module Prompts
      # Gets a prompt, from memory when it was used recently.
      #
      # @param name [String]
      # @param version [Integer, nil]
      # @param label [String, nil] "production", when there is no version or label
      # @param fallback [String, Array<Hash>, nil] what to use when the prompt cannot be loaded
      # @param cache_ttl [Numeric] in seconds; 0 does not use the memory
      # @return [TextPrompt, ChatPrompt]
      # @raise [Error] when the prompt cannot be loaded and there is no fallback
      def get_prompt(name, version: nil, label: nil, fallback: nil, cache_ttl: config.prompt_cache_ttl)
        raise ArgumentError, "give a version or a label, not both" if version && label

        label ||= "production" unless version
        @prompts.fetch([name, version, label], ttl: cache_ttl, fail_fast: !fallback.nil?) do
          Prompt.from_api(api.get(prompt_path(name), version:, label:))
        end
      rescue Error => e
        raise unless fallback

        config.logger.warn("Using the fallback of the prompt #{name.inspect}: #{e.message}")
        Prompt.fallback(name, fallback)
      end

      # Creates a prompt, or a new version of the one that has this name.
      #
      # @param prompt [String, Array<Hash>] text, or messages as { role: "system", content: "You are {{name}}" } and
      #   placeholders as { type: "placeholder", name: "history" }
      # @param labels [Array<String>] "production" makes it the version that {get_prompt} returns by default
      # @return [TextPrompt, ChatPrompt]
      def create_prompt(name:, prompt:, labels: [], tags: nil, config: nil, commit_message: nil)
        type = prompt.is_a?(Array) ? "chat" : "text"
        body = { name:, type:, prompt:, labels:, tags:, config:, commitMessage: commit_message }.compact
        Prompt.from_api(api.post("/api/public/v2/prompts", body)).tap { @prompts.delete(name) }
      end

      # Changes the labels of a version of a prompt, as to deploy it.
      # @return [TextPrompt, ChatPrompt]
      def update_prompt(name:, version:, new_labels:)
        data = api.patch("#{prompt_path(name)}/versions/#{Integer(version)}", { newLabels: new_labels })
        Prompt.from_api(data).tap { @prompts.delete(name) }
      end

      private

      def prompt_path(name)
        "/api/public/v2/prompts/#{escape(name)}"
      end
    end
  end
end
