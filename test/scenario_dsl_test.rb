# frozen_string_literal: true

require "minitest/autorun"

require_relative "../lib/ofnreview/app/scenario_dsl"

# The DSL is parsed by the host (scenario list) and by OFN's RSpec. These tests
# only need the file itself: the blocks are stored, never run.
class ScenarioDSLTest < Minitest::Test
  SOURCE = <<~RUBY
    scenario "Hub 2 can add the variant linked by hub 1" do
      issue 14201
      toggle :linked_variants
      toggle :product_grid_view, for: :manager

      setup do
        remember manager: :someone
      end

      login_as :manager

      step "Open the order cycles page" do
        visit admin_order_cycles_path
      end

      verify "the linked variant is offered" do
        expect(page).to have_content "Apple"
      end

      step "Save" do
        click_on "Save"
      end
    end

    scenario "A guest sees nothing" do
      step "Open the shop" do
        visit shop_path
      end
    end
  RUBY

  def load_scenarios(source = SOURCE)
    OfnReview::ScenarioDSL.load_source(source, "example.rb")
  end

  def test_reads_the_metadata_of_each_scenario
    scenarios = load_scenarios

    assert_equal 2, scenarios.size
    assert_equal "Hub 2 can add the variant linked by hub 1", scenarios.first.title
    assert_equal 14201, scenarios.first.issue
    assert_equal :manager, scenarios.first.login
    assert_equal "A guest sees nothing", scenarios.last.title
    assert_nil scenarios.last.issue
    assert_nil scenarios.last.login
  end

  def test_keeps_toggles_with_and_without_an_actor
    toggles = load_scenarios.first.toggles

    assert_equal %i[linked_variants product_grid_view], toggles.map(&:name)
    assert_nil toggles.first.actor
    assert_equal :manager, toggles.last.actor
  end

  def test_keeps_steps_and_verifies_in_declaration_order
    events = load_scenarios.first.events

    assert_equal %i[step verify step], events.map(&:type)
    assert_equal ["Open the order cycles page", "the linked variant is offered", "Save"],
                 events.map(&:title)
    assert(events.all? { |event| event.block.respond_to?(:call) })
  end

  def test_setup_block_is_kept_and_the_scenario_reads_as_the_file_written_it
    scenario = load_scenarios.first

    refute_nil scenario.setup_block
    assert_equal "example.rb", scenario.file
    assert_nil load_scenarios.last.setup_block
  end

  def test_a_misspelled_toggle_option_is_refused
    error = assert_raises(ArgumentError) do
      load_scenarios('scenario("x") { toggle :linked_variants, forr: :manager }')
    end

    assert_match(/unknown option :forr/, error.message)
  end

  def test_a_scenario_file_error_names_the_file
    error = assert_raises(SyntaxError) do
      load_scenarios("scenario \"x\" do\n")
    end

    assert_match(/example\.rb/, error.message)
  end
end
