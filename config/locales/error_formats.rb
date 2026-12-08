# Attributes whose validation messages are full sentences that already name the field, so their
# full message must not get the attribute name in front of it ("Titel darf nicht leer sein.", not
# "Title Titel darf nicht leer sein."). Read through i18n_customize_full_message, see
# config/initializers/active_model_error_format.rb.
#
# Code, not copy, so this is a Ruby file and not YAML: Weblate reads config/locales/*.yml. It took
# the former error_formats.yml for a language of its own, and its cleanup removed these keys
# because en.yml has no such keys.
#
# Rails looks the format up per attribute, not per error. So list an attribute only if every error
# that can be added to it is a full sentence in every locale. A fragment such as "darf nicht leer
# sein." would otherwise lose its subject. If an attribute gets both, add its full-sentence errors
# with `full_sentence: true` instead, or list them in the model's FULL_SENTENCE_ERRORS if a gem adds
# them (e.g. User#email, see config/initializers/active_model_error_format.rb). The messages
# themselves are translated in the <locale>.yml files, under mongoid.errors.models.<model>.attributes
# and errors.attributes.
full_sentence_attributes = {
  # parent_id only gets "Invalid parent node.", from Actor's before_save and from
  # mongoid-tree's position_in_tree (a node moved below itself)
  actor: %i[parent_id system write_protected],
  role: %i[title description system write_protected],
  user: %i[system write_protected]
}

# Every locale, not only en: a locale's own errors.format would win over an en format reached
# through the fallbacks.
Rails.application.config.i18n.available_locales.index_with do
  models = full_sentence_attributes.transform_values do |attributes|
    # rubocop:disable Style/FormatStringToken -- I18n interpolation syntax, not a format string
    { attributes: attributes.index_with { { format: '%{message}' } } }
    # rubocop:enable Style/FormatStringToken
  end

  { mongoid: { errors: { models: models } } }
end
