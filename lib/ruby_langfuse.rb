# frozen_string_literal: true

require "forwardable"

require_relative "ruby_langfuse/version"
require_relative "ruby_langfuse/errors"
require_relative "ruby_langfuse/media"
require_relative "ruby_langfuse/configuration"
require_relative "ruby_langfuse/client"

# A Ruby SDK for Langfuse. The methods of {Client} are available on this module too, where they use one client that is
# shared by the whole process and configured by {configure} or by the LANGFUSE_* environment variables.
#
#   RubyLangfuse.observe("answer", as_type: :generation, model: "my-model", input: question) do |generation|
#     generation.update(output: call_the_model(question))
#   end
module RubyLangfuse
  @mutex = Mutex.new

  class << self
    extend Forwardable

    # The methods of Client, also the ones of the modules that it includes.
    methods = (Client.ancestors - Object.ancestors).flat_map { |mod| mod.public_instance_methods(false) }
    def_delegators :client, *methods - %i[shutdown config build_attributes queue_media]

    # Yields a {Configuration} and makes the shared client use it from now on.
    def configure
      config = Configuration.new
      yield config if block_given?
      replace_client(Client.new(config))&.shutdown
      nil
    end

    # @return [Client] the shared client, created on the first use
    def client
      @client || @mutex.synchronize { @client ||= Client.new.tap { shut_down_at_exit } }
    end

    # Sends what is pending and stops the shared client. The next call to {client} creates another one.
    #
    # @param timeout [Numeric, nil] in seconds, for everything
    # @return [Boolean] whether everything was sent
    def shutdown(timeout: nil)
      previous = replace_client(nil)
      previous.nil? || previous.shutdown(timeout:)
    end

    private

    # @return [Client, nil] the previous one
    def replace_client(client)
      @mutex.synchronize do
        shut_down_at_exit if client
        @client.tap { @client = client }
      end
    end

    def shut_down_at_exit
      return if @at_exit

      @at_exit = true
      at_exit { shutdown }
    end
  end
end
