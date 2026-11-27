# frozen_string_literal: true

require "method_source"
require_relative "self_agency/version"
require_relative "self_agency/errors"
require_relative "self_agency/configuration"
require_relative "self_agency/sandbox"
require_relative "self_agency/validator"
require_relative "self_agency/generator"
require_relative "self_agency/saver"
require_relative "self_agency/improver"

# SelfAgency — a standalone mixin that gives any class the ability to
# generate and install methods at runtime via an LLM.
#
# Usage:
#   SelfAgency.configure do |config|
#     config.provider = :lms
#     config.model    = "qwen/qwen3.8-27b"
#     config.api_base = "http://localhost:1234/v1"
#   end
#
#   class Foo
#     include SelfAgency
#   end
#
#   foo = Foo.new
#   method_name = foo._("an instance method to add two integers, return the result")
#   foo.send(method_name, 1, 1) #=> 2
#
module SelfAgency
  # ---------------------------------------------------------------------------
  # Class-level API — added to including classes via self.included
  # ---------------------------------------------------------------------------

  module ClassMethods
    # Return the generated source code for +method_name+, or nil if unavailable.
    # Checks LLM-generated source first, then falls back to method_source.
    # LLM-generated methods include the original description as a comment header.
    def _source_for(method_name)
      name = method_name.to_sym
      if (owner = self_agency_source_owner(name))
        code = owner.self_agency_class_sources[name]
        self_agency_comment_header(owner.self_agency_class_descriptions[name]) + code
      else
        self_agency_file_source(instance_method(name))
      end
    rescue NameError, MethodSource::SourceNotFoundError
      nil
    end

    # Return the version history for +method_name+, or an empty array.
    # Each entry is a Hash with keys :code, :description, :instance_id, :at.
    def _source_versions_for(method_name)
      name  = method_name.to_sym
      owner = self_agency_source_owner(name)
      owner ? owner.self_agency_class_source_versions[name] || [] : []
    end

    # Return the nearest class in the ancestry (self first) that holds
    # LLM-generated source for +name+, or nil.
    def self_agency_source_owner(name)
      ancestors.find do |klass|
        klass.is_a?(Class) &&
          klass.respond_to?(:self_agency_class_sources) &&
          klass.self_agency_class_sources.key?(name)
      end
    end

    def self_agency_class_sources
      @self_agency_class_sources ||= {}
    end

    def self_agency_class_descriptions
      @self_agency_class_descriptions ||= {}
    end

    def self_agency_class_source_versions
      @self_agency_class_source_versions ||= {}
    end

    # Scope (:instance, :singleton, :class) each generated method was installed with.
    def self_agency_class_scopes
      @self_agency_class_scopes ||= {}
    end

    # Examples recorded for each generated method; see _improve.
    def self_agency_class_examples
      @self_agency_class_examples ||= {}
    end

    # Return the per-class mutex used to serialize the _() pipeline.
    # Subclasses of an including class never pass through +included+,
    # so their mutex is created on first use.
    def self_agency_mutex
      @self_agency_mutex || SelfAgency::CLASS_MUTEX_INIT.synchronize { @self_agency_mutex ||= Mutex.new }
    end

    # Return the cached sandbox module for the given scope, creating and
    # prepending it on first access.  Reusing a single module per scope
    # prevents anonymous-module accumulation in the ancestor chain.
    def self_agency_sandbox_module(scope)
      case scope
      when :instance
        @self_agency_instance_sandbox ||= begin
          mod = Module.new { include SelfAgency::Sandbox }
          prepend(mod)
          mod
        end
      when :class
        @self_agency_class_sandbox ||= begin
          mod = Module.new { include SelfAgency::Sandbox }
          singleton_class.prepend(mod)
          mod
        end
      end
    end

    private

    def self_agency_comment_header(description)
      return "" unless description
      description.lines.map { |line| "# #{line.chomp}\n" }.join
    end

    def self_agency_file_source(meth)
      comment = meth.comment.to_s
      source  = meth.source
      comment.empty? ? source : comment + source
    end
  end

  # ---------------------------------------------------------------------------
  # Public instance API
  # ---------------------------------------------------------------------------

  # Generate and install a method described by +description+.
  #
  # @param description [String] natural-language description of the method
  # @param scope [Symbol] :instance, :singleton, or :class
  # @param examples [Array<Hash>, nil] expected behavior of the first generated
  #   method, e.g. { args: [1, 2], returns: 3 } or { args: ["a"], raises: TypeError };
  #   recorded for later use by +_improve+
  # @return [Array<Symbol>] the names of the newly defined methods
  # @raise [ArgumentError]    if an example is malformed
  # @raise [GenerationError]  if the LLM returns nil
  # @raise [ValidationError]  if the generated code fails validation
  # @raise [SecurityError]    if the generated code contains dangerous patterns
  def _(description, scope: :instance, examples: nil)
    self.class.self_agency_mutex.synchronize do
      SelfAgency.ensure_configured!
      examples &&= self_agency_normalize_examples(examples)

      self_agency_log(:shape, "Shaping prompt for #{self.class.name} (#{scope})")
      shaped = self_agency_shape(description, scope)
      unless shaped
        raise GenerationError.new("Prompt shaping failed (LLM returned nil)", stage: :shape)
      end
      self_agency_log(:shape, "Shaped spec received")

      max_attempts = SelfAgency.configuration.generation_retries
      last_error   = nil
      gen_vars     = self_agency_generation_vars.merge(shaped_spec: shaped, previous_error: nil, previous_code: nil)
      code         = nil

      max_attempts.times.each do |attempt|
        self_agency_log(:generate, "Generation attempt #{attempt + 1}/#{max_attempts}")
        raw = self_agency_ask_with_template(:generate, **gen_vars)
        unless raw
          raise GenerationError.new(
            "Code generation failed (LLM returned nil)",
            stage: :generate, attempt: attempt + 1
          )
        end
        self_agency_log(:generate, "Raw code received")

        code = self_agency_sanitize(raw)
        begin
          self_agency_validate!(code)
          self_agency_log(:validate, "Validation passed")
          last_error = nil
          break
        rescue ValidationError => e
          self_agency_log(:validate, "Validation failed: #{e.message}")
          last_error = ValidationError.new(e.message, generated_code: e.generated_code, attempt: attempt + 1)
          gen_vars = gen_vars.merge(previous_error: e.message, previous_code: code)
          self_agency_log(:retry, "Retrying due to: #{e.message}") if attempt + 1 < max_attempts
        rescue SecurityError => e
          self_agency_log(:validate, "Security check failed: #{e.message}")
          last_error = SecurityError.new(e.message, matched_pattern: e.matched_pattern, generated_code: e.generated_code)
          gen_vars = gen_vars.merge(previous_error: e.message, previous_code: code)
          self_agency_log(:retry, "Retrying due to: #{e.message}") if attempt + 1 < max_attempts
        end
      end

      raise last_error if last_error

      self_agency_eval(code, scope)

      method_blocks = self_agency_split_methods(code)
      method_names = method_blocks.map do |name, block|
        self_agency_record(name, block, description, scope)
        name
      end
      self_agency_store_examples(method_names.first, examples) if examples && method_names.any?

      self_agency_log(:complete, "Installed #{method_names.size} method(s): #{method_names.join(', ')}")
      method_names
    end
  end

  alias_method :self_agency_generate, :_

  # Return the generated source code for +method_name+, or nil if unavailable.
  # Checks LLM-generated source first, then falls back to method_source.
  # LLM-generated methods include the original description as a comment header.
  def _source_for(method_name)
    name = method_name.to_sym
    if (code = self_agency_sources[name])
      self_agency_comment_header(self_agency_descriptions[name]) + code
    else
      self_agency_file_source(method(name))
    end
  rescue NameError, MethodSource::SourceNotFoundError
    nil
  end

  # Save the object's generated methods as a subclass in a Ruby source file.
  #
  # @param as [String, Symbol] the subclass name (snake_case is converted to CamelCase)
  # @param path [String, nil] output file path (defaults to snake_cased name + .rb)
  # @return [String] the path written to
  # @raise [ArgumentError] if as: is not a String or Symbol
  # @raise [Error] if there are no generated methods to save
  def _save!(as:, path: nil)
    raise ArgumentError, "as: must be a String or Symbol" unless as.is_a?(String) || as.is_a?(Symbol)
    raise Error, "no generated methods to save" if self_agency_sources.empty?

    class_name  = self_agency_to_class_name(as)
    file_path   = path || "#{self_agency_to_snake_case(class_name)}.rb"
    parent_name = self.class.name
    raise Error, "cannot save anonymous class" unless parent_name

    parent_source = Object.const_source_location(parent_name)&.first

    require_path = if parent_source
      self_agency_relative_require(file_path, parent_source)
    end

    source = self_agency_build_subclass_source(
      class_name, parent_name, require_path,
      self_agency_sources, self_agency_descriptions
    )

    File.write(file_path, source)
    file_path
  end

  # Override in your class to persist or log generated methods.
  def on_method_generated(method_name, scope, code)
    # no-op by default
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------
  private

  def self_agency_comment_header(description)
    return "" unless description
    description.lines.map { |line| "# #{line.chomp}\n" }.join
  end

  def self_agency_file_source(meth)
    comment = meth.comment.to_s
    source  = meth.source
    comment.empty? ? source : comment + source
  end

  # Lazily initialized Hash storing generated source code keyed by method name.
  def self_agency_sources
    @self_agency_sources ||= {}
  end

  def self_agency_descriptions
    @self_agency_descriptions ||= {}
  end

  def self_agency_scopes
    @self_agency_scopes ||= {}
  end

  # Record +code+ as the live version of +name+ on this instance and its
  # class, append it to the version history, and fire the lifecycle hook.
  def self_agency_record(name, code, description, scope)
    klass = self.class

    self_agency_sources[name]      = code
    self_agency_descriptions[name] = description
    self_agency_scopes[name]       = scope

    klass.self_agency_class_sources[name]      = code
    klass.self_agency_class_descriptions[name] = description
    klass.self_agency_class_scopes[name]       = scope
    (klass.self_agency_class_source_versions[name] ||= []) << {
      code:        code,
      description: description,
      scope:       scope,
      instance_id: object_id,
      at:          Time.now
    }

    on_method_generated(name, scope, code)
  end

  # Split code containing one or more method definitions into
  # an Array of [method_name_symbol, method_source_string] pairs.
  def self_agency_split_methods(code)
    blocks = code.scan(/^(def\s+(?:self\.)?\w+[?!=]?.*?^end)/m)
    blocks.map do |match|
      block = match[0]
      name  = block.match(/\bdef\s+(self\.)?(\w+[?!=]?)/)[2].to_sym
      [name, block]
    end
  end

  # Evaluate the code inside the cached sandboxed module for this scope.
  # Reuses a single module per scope to avoid MRO accumulation.
  # The label becomes the methods' source_location file, so backtraces
  # name the class and method instead of this file.
  def self_agency_eval(code, scope)
    label = self_agency_eval_label(code, scope)

    case scope
    when :instance
      self.class.self_agency_sandbox_module(:instance).module_eval(code, label, 1)
    when :singleton
      self_agency_singleton_sandbox_module.module_eval(code, label, 1)
    when :class
      class_code = code.gsub(/\bdef\s+self\./, "def ")
      self.class.self_agency_sandbox_module(:class).module_eval(class_code, label, 1)
    else
      raise ValidationError, "unknown scope: #{scope.inspect}"
    end
  end

  # Build the pseudo-filename for generated code, e.g.
  #   "(self_agency Foo#add)", "(self_agency Foo.build)",
  #   "(self_agency Foo(singleton)#greet)"
  def self_agency_eval_label(code, scope)
    owner     = self.class.name || "anonymous class"
    separator = scope == :class ? "." : "#"
    owner    += "(singleton)" if scope == :singleton
    names     = self_agency_split_methods(code).map(&:first).join(",")
    "(self_agency #{owner}#{separator}#{names})"
  end

  # Log a pipeline event via the configured logger.
  # Accepts a callable (receives stage, message) or a Logger-compatible object.
  def self_agency_log(stage, message)
    logger = SelfAgency.configuration.logger
    return unless logger

    if logger.respond_to?(:call)
      logger.call(stage, message)
    elsif logger.respond_to?(:debug)
      logger.debug("[SelfAgency:#{stage}] #{message}")
    end
  end

  # Return the cached singleton-scope sandbox module for this instance.
  def self_agency_singleton_sandbox_module
    @self_agency_singleton_sandbox ||= begin
      mod = Module.new { include SelfAgency::Sandbox }
      singleton_class.prepend(mod)
      mod
    end
  end
end
