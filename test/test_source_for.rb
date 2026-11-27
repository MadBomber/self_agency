# frozen_string_literal: true

require "test_helper"

class SourceParent
  include SelfAgency
end

class SourceChild < SourceParent; end

class TestSourceFor < Minitest::Test
  def setup
    SelfAgency.reset!
  end

  # --------------------------------------------------------------------------
  # _source_for — returns generated source code
  # --------------------------------------------------------------------------

  def test_source_returns_nil_for_unknown_method
    obj = SampleClass.new
    assert_nil obj._source_for(:nonexistent)
  end

  def test_source_returns_code_after_generation
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    generated_code = "def self_agency_src_test(a, b)\n  a + b\nend"

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end

    obj._("add two numbers")
    result = obj._source_for(:self_agency_src_test)
    assert_equal "# add two numbers\n#{generated_code}", result
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_src_test) if sandbox&.method_defined?(:self_agency_src_test)
  end

  def test_source_accepts_string_argument
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    generated_code = "def self_agency_src_str(x)\n  x * 2\nend"

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end

    obj._("double a number")
    result = obj._source_for("self_agency_src_str")
    assert_equal "# double a number\n#{generated_code}", result
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_src_str) if sandbox&.method_defined?(:self_agency_src_str)
  end

  def test_source_tracks_multiple_methods
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    code_a = "def self_agency_src_a\n  1\nend"
    code_b = "def self_agency_src_b\n  2\nend"
    call_count = 0

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape then "spec"
      when :generate
        call_count += 1
        call_count == 1 ? code_a : code_b
      end
    end

    obj._("first method")
    obj._("second method")
    assert_equal "# first method\n#{code_a}", obj._source_for(:self_agency_src_a)
    assert_equal "# second method\n#{code_b}", obj._source_for(:self_agency_src_b)
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_src_a) if sandbox&.method_defined?(:self_agency_src_a)
    sandbox.remove_method(:self_agency_src_b) if sandbox&.method_defined?(:self_agency_src_b)
  end

  def test_source_includes_multiline_description_as_comment
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    generated_code = "def self_agency_src_multi\n  true\nend"

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end

    obj._("add two numbers\nand return the result")
    expected = "# add two numbers\n# and return the result\n#{generated_code}"
    assert_equal expected, obj._source_for(:self_agency_src_multi)
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_src_multi) if sandbox&.method_defined?(:self_agency_src_multi)
  end

  # --------------------------------------------------------------------------
  # _source_for — class-level access
  # --------------------------------------------------------------------------

  def test_class_source_for_returns_nil_for_unknown_method
    assert_nil SampleClass._source_for(:nonexistent)
  end

  def test_class_source_for_returns_code_after_generation
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    generated_code = "def self_agency_cls_src_test\n  42\nend"

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end

    obj._("a method")
    assert_equal "# a method\n#{generated_code}", SampleClass._source_for(:self_agency_cls_src_test)
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_cls_src_test) if sandbox&.method_defined?(:self_agency_cls_src_test)
  end

  def test_class_source_for_accepts_string_argument
    SelfAgency.reset!
    configure_self_agency!
    obj = SampleClass.new

    generated_code = "def self_agency_cls_str\n  99\nend"

    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end

    obj._("a method")
    assert_equal "# a method\n#{generated_code}", SampleClass._source_for("self_agency_cls_str")
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_cls_str) if sandbox&.method_defined?(:self_agency_cls_str)
  end

  # --------------------------------------------------------------------------
  # _source_for — fallback to method_source for file-defined methods
  # --------------------------------------------------------------------------

  def test_instance_source_for_falls_back_to_method_source
    obj = SampleClass.new
    source = obj._source_for(:file_defined_method)
    assert_includes source, "def file_defined_method"
    assert_includes source, '"from file"'
  end

  def test_class_source_for_falls_back_to_method_source
    source = SampleClass._source_for(:file_defined_method)
    assert_includes source, "def file_defined_method"
    assert_includes source, '"from file"'
  end

  def test_instance_source_for_includes_comments
    obj = SampleClass.new
    source = obj._source_for(:commented_method)
    assert_includes source, "# Adds two numbers together."
    assert_includes source, "# Returns the sum."
    assert_includes source, "def commented_method(a, b)"
  end

  def test_class_source_for_includes_comments
    source = SampleClass._source_for(:commented_method)
    assert_includes source, "# Adds two numbers together."
    assert_includes source, "# Returns the sum."
    assert_includes source, "def commented_method(a, b)"
  end

  def test_instance_source_for_returns_nil_for_nonexistent_method
    obj = SampleClass.new
    assert_nil obj._source_for(:totally_nonexistent)
  end

  def test_class_source_for_returns_nil_for_nonexistent_method
    assert_nil SampleClass._source_for(:totally_nonexistent)
  end

  # --------------------------------------------------------------------------
  # _source_versions_for — version history tracking
  # --------------------------------------------------------------------------

  def test_source_versions_for_returns_empty_array_for_unknown_method
    assert_equal [], SampleClass._source_versions_for(:nonexistent)
  end

  def test_two_instances_same_method_name_tracks_both_versions
    SelfAgency.reset!
    configure_self_agency!

    code_v1 = "def self_agency_ver_test\n  1\nend"
    code_v2 = "def self_agency_ver_test\n  2\nend"

    obj1 = SampleClass.new
    obj1.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then code_v1
      end
    end
    obj1._("version one")

    obj2 = SampleClass.new
    obj2.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then code_v2
      end
    end
    obj2._("version two")

    versions = SampleClass._source_versions_for(:self_agency_ver_test)
    assert_equal 2, versions.length

    assert_equal code_v1, versions[0][:code]
    assert_equal "version one", versions[0][:description]
    assert_equal obj1.object_id, versions[0][:instance_id]
    assert_instance_of Time, versions[0][:at]

    assert_equal code_v2, versions[1][:code]
    assert_equal "version two", versions[1][:description]
    assert_equal obj2.object_id, versions[1][:instance_id]
    assert_instance_of Time, versions[1][:at]

    # _source_for still returns the most recent
    assert_equal "# version two\n#{code_v2}", SampleClass._source_for(:self_agency_ver_test)
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_ver_test) if sandbox&.method_defined?(:self_agency_ver_test)
  end

  def test_source_versions_for_accepts_string_argument
    SelfAgency.reset!
    configure_self_agency!

    generated_code = "def self_agency_ver_str\n  true\nend"
    obj = SampleClass.new
    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      case name
      when :shape    then "spec"
      when :generate then generated_code
      end
    end
    obj._("a method")

    versions = SampleClass._source_versions_for("self_agency_ver_str")
    assert_equal 1, versions.length
    assert_equal generated_code, versions[0][:code]
  ensure
    sandbox = SampleClass.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:self_agency_ver_str) if sandbox&.method_defined?(:self_agency_ver_str)
  end

  # --------------------------------------------------------------------------
  # Subclasses see methods generated on their parent
  # --------------------------------------------------------------------------

  def test_subclass_source_for_finds_method_generated_on_parent
    configure_self_agency!
    generated_code = "def sa_inherited_src\n  1\nend"
    obj = SourceParent.new
    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **_vars|
      name == :shape ? "spec" : generated_code
    end
    obj._("a parent method")

    assert_equal "# a parent method\n#{generated_code}", SourceChild._source_for(:sa_inherited_src)
    assert_equal 1, SourceChild._source_versions_for(:sa_inherited_src).length
  ensure
    sandbox = SourceParent.instance_variable_get(:@self_agency_instance_sandbox)
    sandbox.remove_method(:sa_inherited_src) if sandbox&.method_defined?(:sa_inherited_src)
  end

  def test_subclass_generation_shadows_parent_source
    configure_self_agency!
    [[SourceParent, "def sa_shadowed\n  :parent\nend", "parent version"],
     [SourceChild,  "def sa_shadowed\n  :child\nend",  "child version"]].each do |klass, code, desc|
      obj = klass.new
      obj.define_singleton_method(:self_agency_ask_with_template) do |name, **_vars|
        name == :shape ? "spec" : code
      end
      obj._(desc)
    end

    assert_equal "# child version\ndef sa_shadowed\n  :child\nend", SourceChild._source_for(:sa_shadowed)
    assert_equal "# parent version\ndef sa_shadowed\n  :parent\nend", SourceParent._source_for(:sa_shadowed)
  ensure
    [SourceParent, SourceChild].each do |klass|
      sandbox = klass.instance_variable_get(:@self_agency_instance_sandbox)
      sandbox.remove_method(:sa_shadowed) if sandbox&.method_defined?(:sa_shadowed)
    end
  end
end
