# frozen_string_literal: true

require_relative "../test_helper"

class LocaleFileTest < OfnReviewTest
  def test_removing_keys_from_one_locale_is_fine
    diff = diff_from(modified_file("config/locales/fr.yml",
                                   hunk(at: 12, removed: ['  obsolete_key: "Ancien"'])))

    assert_empty run_check(OfnReview::Checks::LocaleFile, diff)
  end

  def test_adding_a_key_to_one_locale_is_an_error
    diff = diff_from(modified_file("config/locales/fr.yml",
                                   hunk(at: 12, added: ['  new_key: "Nouveau"'])))

    findings = run_check(OfnReview::Checks::LocaleFile, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "1 non-English locale file(s) (fr)"
    assert_equal "config/locales/fr.yml", findings.first.path
  end

  def test_adding_keys_to_many_locales_is_one_aggregated_warning
    diff = diff_from(
      %w[fr de es nl pt].map do |locale|
        modified_file("config/locales/#{locale}.yml", hunk(at: 5, added: ['  new_key: "x"']))
      end.join
    )

    findings = run_check(OfnReview::Checks::LocaleFile, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "5 non-English locale file(s)"
  end

  def test_adding_keys_to_english_is_fine
    diff = diff_from(modified_file("config/locales/en.yml",
                                   hunk(at: 5, added: ['  new_key: "x"'])))

    assert_empty run_check(OfnReview::Checks::LocaleFile, diff)
  end

  def test_rewriting_a_line_identically_is_not_a_change
    diff = diff_from(modified_file("config/locales/fr.yml",
                                   hunk(at: 5, removed: ['  key: "x"'], added: ['  key: "x"'])))

    assert_empty run_check(OfnReview::Checks::LocaleFile, diff)
  end
end
