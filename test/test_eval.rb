# frozen_string_literal: true

require "test_helper"

class EvalTarget
  include SelfAgency
end

class TestEval < Minitest::Test
  def setup
    SelfAgency.reset!
  end

  def teardown
    %i[@self_agency_instance_sandbox @self_agency_class_sandbox].each do |ivar|
      sandbox = EvalTarget.instance_variable_get(ivar)
      next unless sandbox

      sandbox.instance_methods(false).each { |m| sandbox.remove_method(m) }
      sandbox.singleton_methods(false).each { |m| sandbox.singleton_class.remove_method(m) }
    end
  end

  # --------------------------------------------------------------------------
  # :class scope with more than one method
  # --------------------------------------------------------------------------

  def test_class_scope_installs_every_class_method_on_the_class
    code = "def self.sa_first\n  1\nend\n\ndef self.sa_second\n  2\nend"

    EvalTarget.new.send(:self_agency_eval, code, :class)

    assert_equal 1, EvalTarget.sa_first
    assert_equal 2, EvalTarget.sa_second
  end

  def test_class_scope_leaves_nothing_on_the_sandbox_module_itself
    code = "def self.sa_first\n  1\nend\n\ndef self.sa_second\n  2\nend"

    EvalTarget.new.send(:self_agency_eval, code, :class)

    sandbox = EvalTarget.self_agency_sandbox_module(:class)
    assert_empty sandbox.singleton_methods(false)
  end

  # --------------------------------------------------------------------------
  # Source location of generated methods
  # --------------------------------------------------------------------------

  def test_instance_method_source_location_names_class_and_method
    EvalTarget.new.send(:self_agency_eval, "def sa_add(x, y)\n  x + y\nend", :instance)

    file, line = EvalTarget.instance_method(:sa_add).source_location
    assert_equal "(self_agency EvalTarget#sa_add)", file
    assert_equal 1, line
  end

  def test_class_method_source_location_names_class_and_method
    EvalTarget.new.send(:self_agency_eval, "def self.sa_cls\n  1\nend", :class)

    file, = EvalTarget.method(:sa_cls).source_location
    assert_equal "(self_agency EvalTarget.sa_cls)", file
  end

  def test_singleton_method_source_location_names_class_and_method
    obj = EvalTarget.new
    obj.send(:self_agency_eval, "def sa_single\n  1\nend", :singleton)

    file, = obj.method(:sa_single).source_location
    assert_equal "(self_agency EvalTarget(singleton)#sa_single)", file
  end

  def test_backtrace_points_at_the_generated_line
    EvalTarget.new.send(:self_agency_eval, "def sa_boom\n  x = 1\n  x + nil\nend", :instance)

    error = assert_raises(TypeError) { EvalTarget.new.sa_boom }
    frame = error.backtrace_locations.find { |loc| loc.path.start_with?("(self_agency") }
    assert_equal "(self_agency EvalTarget#sa_boom)", frame.path
    assert_equal 3, frame.lineno
  end

  # --------------------------------------------------------------------------
  # self_agency_eval_label — tested in isolation
  # --------------------------------------------------------------------------

  def test_eval_label_lists_every_method_name
    code = "def sa_a\n  1\nend\n\ndef sa_b\n  2\nend"
    label = EvalTarget.new.send(:self_agency_eval_label, code, :instance)
    assert_equal "(self_agency EvalTarget#sa_a,sa_b)", label
  end

  def test_eval_label_for_anonymous_class
    obj = Class.new { include SelfAgency }.new
    label = obj.send(:self_agency_eval_label, "def sa_x\n  1\nend", :instance)
    assert_equal "(self_agency anonymous class#sa_x)", label
  end
end
