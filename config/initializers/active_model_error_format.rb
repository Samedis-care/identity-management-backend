module ActiveModel
  # == Active \Model \Error
  #
  # Represents one single error
  class Error
    # MOD: an error added with `full_sentence: true` renders as its message alone. Use it for a
    # message that is a full sentence when its attribute also gets fragments such as "can't be
    # blank": a format '%{message}' in config/locales/error_formats.rb applies to every error of
    # the attribute and would strip the subject from those. Validators pass their options on to
    # errors.add, so it also works as `validates :name, uniqueness: { full_sentence: true }`.
    #
    # A message option, like :message: it stays out of #details and out of the options that
    # errors.added? compares.
    MESSAGE_OPTIONS << :full_sentence unless MESSAGE_OPTIONS.include?(:full_sentence)

    def full_message
      return message if full_sentence?

      self.class.full_message(attribute, message, @base)
    end

    def self.full_message(attribute, message, base) # :nodoc:
      return message if attribute == :base

      base_class = base.class
      attribute = attribute.to_s

      if i18n_customize_full_message && base_class.respond_to?(:i18n_scope)

        attribute = attribute.remove(/\[\d+\]/)
        parts = attribute.split(".")
        attribute_name = parts.pop
        namespace = parts.join("/") unless parts.empty?
        attributes_scope = "#{base_class.i18n_scope}.errors.models"

        if namespace
          defaults = base_class.lookup_ancestors.map do |klass|
            [
              :"#{attributes_scope}.#{klass.model_name.i18n_key}/#{namespace}.attributes.#{attribute_name}.format",
              :"#{attributes_scope}.#{klass.model_name.i18n_key}/#{namespace}.format",
            ]
          end
        else
          defaults = base_class.lookup_ancestors.map do |klass|
            [
              :"#{attributes_scope}.#{klass.model_name.i18n_key}.attributes.#{attribute_name}.format",
              :"#{attributes_scope}.#{klass.model_name.i18n_key}.format",
            ]
          end
        end

        defaults.flatten!
      else
        defaults = []
      end

      attr_name = attribute.tr(".", "_").humanize
      attr_name = base_class.human_attribute_name(attribute, {
        default: attr_name,
        base: base,
      })

      # MOD: don't add attribute name as prefix
      # if the translated attribute is already included 
      # in the localized message.
      if message =~ Regexp.new(/\b#{attr_name}\b/i)
        defaults << "%{message}"
      end
      defaults << :"errors.format"
      defaults << "%{attribute} %{message}"

      I18n.t(defaults.shift,
        default:  defaults,
        attribute: attr_name,
        message:   message)
    end

    private

    # An error that a gem adds can't get the option. A model lists those in FULL_SENTENCE_ERRORS
    # instead, by attribute and type (e.g. User's errors from Devise).
    def full_sentence?
      return true if options[:full_sentence]

      model = @base.class
      model.const_defined?(:FULL_SENTENCE_ERRORS) && model::FULL_SENTENCE_ERRORS.fetch(attribute, []).include?(type)
    end
  end

end
