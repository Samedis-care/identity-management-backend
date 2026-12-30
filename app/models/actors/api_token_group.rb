module Actors

  # Holds the roles of exactly one ApiToken (Samedis-care/samedis-care-issues#3940).
  #
  # Roles live on group actors only, so a token's rights do too: the access
  # control UI ticks roles on the token, and IM writes them onto this group.
  # It is never a profile and never takes members:
  #
  # - Its own _type keeps it out of every listing that asks for groups by type
  #   (Actor.groups, AccessControl, the pickers), all of which match
  #   'Actors::Group' exactly.
  # - It sits directly below the tenant, outside the organization, so it does
  #   not widen Tenant#available_role_ids, which is read from the organization's
  #   groups.
  # - Actors::Mapping refuses it as a parent, so no user can be mapped into it
  #   by any path (Actors::Group.where includes subclasses).
  class ApiTokenGroup < Group

    def self.name_for(api_token)
      "api-token-#{api_token.id}"
    end

    def map_into!(*)
      raise ArgumentError, 'an API token group takes no members'
    end

  end

end
