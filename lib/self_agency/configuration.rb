# frozen_string_literal: true

require "ruby_llm"
require "ruby_llm/template"

module SelfAgency
  CONFIG_MUTEX = Mutex.new
  # Guards lazy creation of per-class mutexes (subclasses of an including class)
  CLASS_MUTEX_INIT = Mutex.new
  # Providers that ship as their own gem, loaded on demand by configure.
  PROVIDER_GEMS = { lms: "ruby_llm-providers-lms" }.freeze

  class Configuration
    attr_accessor :provider, :model, :api_base,
                  :request_timeout, :max_retries, :retry_interval,
                  :template_directory, :generation_retries, :logger,
                  :improvement_rounds, :example_timeout

    def initialize
      @provider           = :lms
      @model              = "qwen/qwen3.8-27b"
      @api_base           = "http://localhost:1234/v1"
      @request_timeout    = 120
      @max_retries        = 1
      @retry_interval     = 0.5
      @template_directory = File.join(__dir__, "prompts")
      @generation_retries = 3
      @logger             = nil
      @improvement_rounds = 3
      @example_timeout    = 5
    end
  end

  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      CONFIG_MUTEX.synchronize do
        yield(configuration)
        apply_ruby_llm_config!
        configuration
      end
    end

    def reset!
      CONFIG_MUTEX.synchronize do
        @configuration = Configuration.new
        @configured = false
      end
    end

    def ensure_configured!
      raise Error, "SelfAgency.configure has not been called" unless @configured
    end

    def included(base)
      base.extend(ClassMethods)
      base.instance_variable_set(:@self_agency_mutex, Mutex.new)
    end

    # Require the gem that supplies +provider+ when it is not part of
    # ruby_llm itself. Providers built into ruby_llm need nothing loaded.
    # @raise [Error] if the provider's gem is not installed
    def load_provider!(provider)
      gem_name = PROVIDER_GEMS[provider.to_sym]
      return unless gem_name

      require gem_name.tr("-", "/")
    rescue LoadError
      raise Error, "provider #{provider.inspect} needs the #{gem_name} gem; add it to your Gemfile"
    end

    private

    def apply_ruby_llm_config!
      cfg = configuration
      load_provider!(cfg.provider)
      provider_key = :"#{cfg.provider}_api_base"

      RubyLLM.configure do |c|
        c.public_send(:"#{provider_key}=", cfg.api_base) if c.respond_to?(:"#{provider_key}=")
        c.request_timeout = cfg.request_timeout
        c.max_retries     = cfg.max_retries
        c.retry_interval  = cfg.retry_interval
      end

      RubyLLM::Template.configure do |c|
        c.template_directory = cfg.template_directory
      end

      @configured = true
    end
  end
end
