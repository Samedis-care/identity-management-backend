# A tenant's API token in access control (Samedis-care/samedis-care-issues#3940).
# `key` is set only in the answer to the create request: IM keeps no copy.
class ApiTokenSerializer
  include JSONAPI::Serializer

  set_type :api_token

  attribute(:id) { |token| token.id.to_s }
  attribute(:tenant_id) { |token| token.tenant_id.to_s }
  attributes :name, :prefix, :app
  attribute(:role_ids, &:role_ids)
  attribute(:key, if: proc { |token| token.key.present? }, &:key)
  attribute(:expires_at) { |token| token.expires_at&.iso8601 }
  attribute(:last_used_at) { |token| token.last_used_at&.iso8601 }
  attribute(:revoked_at) { |token| token.revoked_at&.iso8601 }
  attribute(:created_at) { |token| token.created_at&.iso8601 }
  attribute(:created_by_id) { |token| token.created_by_id&.to_s }
  attribute(:created_by_name, &:created_by_name)
  attribute(:active, &:active?)

  class Schema < JsonApi::Schema

    def schema_record
      proc do
        string :id, description: 'unique record id'
        string :type, default: 'api_token', description: 'defines the class of the data'

        object :attributes, description: 'the main attributes of this record' do
          string :id, read_only: true, description: 'unique record id'
          string :tenant_id, read_only: true, description: 'the tenant the token belongs to and acts in'
          string :name, description: 'name of the integration that uses the token, at most 100 characters'
          string :prefix, read_only: true, description: 'first characters of the key, to recognise it'
          string :app, read_only: true, description: 'the app the token is valid for'
          array :role_ids, description: 'ids of the roles the token holds; at least one, ' \
                                        'from the roles this tenant`s profiles may have' do
            items type: :string
          end
          string :key, read_only: true, nullable: true,
                       description: 'the plain key; only in the answer to creating the token, never again'
          string :expires_at, format: 'date-time',
                              description: 'mandatory on creation, at most 2 years ahead; cannot be changed'
          string :last_used_at, format: 'date-time', read_only: true, nullable: true,
                                description: 'last exchange of the key or lookup of its principal'
          string :revoked_at, format: 'date-time', read_only: true, nullable: true, description: 'when it was revoked'
          string :created_at, format: 'date-time', read_only: true, description: 'created date'
          string :created_by_id, read_only: true, nullable: true, description: 'id of the user who created it'
          string :created_by_name, read_only: true, nullable: true, description: 'name of that user at the time'
          boolean :active, read_only: true, description: 'neither revoked nor expired'
        end
      end
    end

  end
end
